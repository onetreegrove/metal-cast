#!/usr/bin/env python3
"""Run a two-window endurance test through an isolated, shaped ADB transport."""
import argparse
import asyncio
import contextlib
import ipaddress
import json
import os
from pathlib import Path
import random
import re
import signal
import socket
import time
import uuid

from desktop_stress_report import report

ROOT = Path(__file__).resolve().parent.parent
ADB = str(ROOT / "Resources" / "adb")
LOCAL = "127.0.0.1"

# Round-trip propagation delay, one-way jitter and aggregate downlink Mbps.
PROFILES = {
    "setup": (0, 0, 0), "baseline": (0, 0, 0), "recovery": (0, 0, 0),
    "weak": (140, 16, 6), "severe": (320, 28, 2), "bursts": (60, 20, 4),
    "cleanup": (0, 0, 0),
}


def plan(seconds, natural):
    if natural:
        return [{"name": "baseline", "seconds": seconds}]
    # Repeat the same profile without resizing, changing focus or relaunching.
    cycles = max(1, seconds // 330)
    block = seconds // cycles
    times = [min(45, block // 8), min(50, block // 6), min(40, block // 7), min(45, block // 7)]
    stages = list(zip(("baseline", "weak", "severe", "bursts", "recovery"), times + [block - sum(times)]))
    result = [dict(name=name, seconds=n) for name, n in stages] * cycles
    result[-1] = dict(name="recovery", seconds=result[-1]["seconds"] + seconds % cycles)
    return result


class Relay:
    """Byte-preserving, bounded FIFO in each direction. No payload capture."""
    def __init__(self, endpoint, directory):
        self.endpoint = endpoint
        self.directory = directory
        self.phase = "setup"
        self.since = time.monotonic()
        self.used = False
        self.rx = self.tx = 0

    async def sample(self):
        with (self.directory / "wire.csv").open("x") as log:
            print("sec,phase,rx_bytes,tx_bytes", file=log)
            start = last = time.monotonic()
            while True:
                now = time.monotonic()
                with contextlib.suppress(FileNotFoundError):
                    phase = (self.directory / "phase").read_text().strip()
                    if phase != self.phase and phase in PROFILES:
                        self.phase, self.since = phase, now
                        print(f"phase={phase} elapsed={now-start:.1f}s", flush=True)
                if now - last >= 1:
                    print(f"{now-start:.3f},{self.phase},{self.rx},{self.tx}", file=log, flush=True)
                    last = now
                await asyncio.sleep(0.05)

    async def pipe(self, reader, writer, down):
        # Pipeline propagation; sleeping per read would turn RTT into a bandwidth cap.
        queue = asyncio.Queue(maxsize=24)
        rng = random.Random(2026 if down else 2027)

        async def ingest():
            while True:
                try:
                    data = await reader.read(16384)
                except ConnectionError:
                    data = b""
                now = time.monotonic()
                delay, jitter, rate = PROFILES[self.phase]
                if self.phase == "bursts" and (now - self.since) % 6 < 0.45:
                    delay += 700
                due = now + max(0, delay / 2 + rng.uniform(-jitter, jitter)) / 1000
                await queue.put((due, rate if down else 0, data))
                if not data:
                    return

        source = asyncio.create_task(ingest())
        try:
            while True:
                due, rate, data = await queue.get()
                if not data:
                    return
                if rate:
                    due = max(time.monotonic(), due) + len(data) * 8 / (rate * 1e6)
                if due > time.monotonic():
                    await asyncio.sleep(due - time.monotonic())
                writer.write(data)
                await writer.drain()
                if down:
                    self.rx += len(data)
                else:
                    self.tx += len(data)
        finally:
            source.cancel()
            await asyncio.gather(source, return_exceptions=True)

    async def client(self, reader, writer):
        if self.used:
            writer.close()
            return
        self.used = True
        peer = None
        tasks = []
        try:
            remote, peer = await asyncio.wait_for(asyncio.open_connection(*self.endpoint), 6)
            tasks = [asyncio.create_task(self.pipe(reader, peer, False)),
                     asyncio.create_task(self.pipe(remote, writer, True))]
            await asyncio.wait(tasks, return_when=asyncio.FIRST_COMPLETED)
        finally:
            for task in tasks:
                task.cancel()
            await asyncio.gather(*tasks, return_exceptions=True)
            writer.close()
            if peer:
                peer.close()


async def command(*args, timeout=12):
    process = await asyncio.create_subprocess_exec(*args, stdout=asyncio.subprocess.PIPE, stderr=asyncio.subprocess.PIPE)
    try:
        out, err = await asyncio.wait_for(process.communicate(), timeout)
        if process.returncode:
            raise RuntimeError(err.decode(errors="replace")[:250])
        return out.decode().strip()
    finally:
        await stop(process)


async def stop(process, group=False):
    if process and process.returncode is None:
        def send(sig):
            with contextlib.suppress(ProcessLookupError):
                if group:
                    os.killpg(process.pid, sig)
                else:
                    process.send_signal(sig)
        send(signal.SIGTERM)
        try:
            await asyncio.wait_for(process.wait(), 5)
        except asyncio.TimeoutError:
            send(signal.SIGKILL)
            await process.wait()


# Read aggregate scrcpy server counters only. The launcher shell also has
# "scrcpy.Server" in its arguments, but holds no codec or virtual display.
ANDROID_USAGE = """
ps -A -o PID,RSS,NAME,ARGS | grep '[c]om.genymobile.scrcpy.Server' |
while read pid rss name args; do
    case "$name" in
        app_process*|scrcpy*)
            threads=$(awk '/^Threads:/ {print $2}' /proc/$pid/status 2>/dev/null)
            fds=$(ls -1 /proc/$pid/fd 2>/dev/null | wc -l)
            echo "$pid $rss ${threads:-0} $fds"
            ;;
    esac
done
"""


async def sample_android(adb, relay):
    start = time.monotonic()
    previous = None
    with (relay.directory / "android.csv").open("x") as log:
        print("sec,phase,servers,rss_mib,fd,threads,changed", file=log)
        while relay.phase == "setup":
            await asyncio.sleep(0.2)
        while relay.phase != "cleanup":
            phase = relay.phase
            now = time.monotonic()
            try:
                output = await command(*adb, "shell", ANDROID_USAGE)
                rows = [list(map(int, row.split())) for row in output.splitlines()]
                if relay.phase == "cleanup":
                    return
                if rows and all(len(r) == 4 and min(r) > 0 for r in rows):
                    pids = {r[0] for r in rows}
                    rss, threads, fds = [sum(column) for column in list(zip(*rows))[1:]]
                    changed = previous is not None and pids != previous
                    previous = pids
                    print(f"{now-start:.2f},{phase},{len(rows)},{rss/1024:.2f},{fds},{threads},{int(changed)}",
                          file=log, flush=True)
            except (asyncio.TimeoutError, RuntimeError, ValueError):
                # Some builds restrict /proc access. Never substitute zero usage.
                pass
            await asyncio.sleep(max(0, 30 - (time.monotonic()-now)))


async def run(args, directory):
    rows = (await command(ADB, "devices", "-l")).splitlines()
    devices = [row.split()[0] for row in rows if re.search(r"\sdevice\s", row) and
               f"transport_id:{args.transport}" in row.split()]
    if len(devices) != 1:
        raise RuntimeError("Select one authorized online IPv4 Wi-Fi transport")
    host, _, port = devices[0].rpartition(":")
    if not port.isdigit() or not host or not 0 < int(port) <= 65535:
        raise RuntimeError("Use a TCP device with an IPv4 address and port")
    address = ipaddress.IPv4Address(host)
    if not address.is_private or address.is_loopback or address.is_link_local or address.is_reserved or address.is_unspecified:
        raise RuntimeError("Use a private test network")
    target = [ADB, "-t", str(args.transport)]
    identity = ["shell", "cat", "/proc/sys/kernel/random/boot_id"]
    boot = uuid.UUID(await command(*target, *identity))
    before = await command(*target, "reverse", "--list")
    if await command(*target, "shell", "ps -A -o ARGS | grep '[c]om.genymobile.scrcpy.Server' | wc -l") != "0":
        raise RuntimeError("Use an idle device without scrcpy sessions")
    relay = Relay((host, int(port)), directory)
    listener = await asyncio.start_server(relay.client, LOCAL, 0)
    serial = f"{LOCAL}:{listener.sockets[0].getsockname()[1]}"
    with socket.socket() as reserved:
        reserved.bind((LOCAL, 0))
        server_port = reserved.getsockname()[1]
    # The bundled adb can bind tcp:PORT. Swift requires the explicit loopback address.
    endpoint = f"tcp:{server_port}"
    env = dict(os.environ, ADB_SERVER_SOCKET=f"tcp:{LOCAL}:{server_port}", ADB_MDNS_AUTO_CONNECT="0",
               METALCAST_STRESS_DIR=str(directory), METALCAST_STRESS_SERIAL=serial, METALCAST_TEST_SCRCPY=args.version)
    for key in ("ANDROID_ADB_SERVER_ADDRESS", "ANDROID_ADB_SERVER_PORT", "METALCAST_MOCK_RENDERER"):
        env.pop(key, None)
    server = test = sampler = None
    stats = asyncio.create_task(relay.sample())
    try:
        with (directory / "adb.log").open("x") as log:
            server = await asyncio.create_subprocess_exec(ADB, "-L", endpoint, "--one-device", "metalcast-test-only",
                                                          "server", "nodaemon", stdout=log, stderr=log, env=env)
        for _ in range(100):
            if server.returncode is not None:
                raise RuntimeError("Isolated adb exited. Check adb.log")
            try:
                _, writer = await asyncio.open_connection(LOCAL, server_port)
                writer.close()
                break
            except OSError:
                await asyncio.sleep(0.05)
        else:
            raise RuntimeError("Isolated ADB startup timed out")
        adb = [ADB, "-L", endpoint]
        await command(*adb, "connect", serial)
        await command(*adb, "-s", serial, "wait-for-device")
        if uuid.UUID(await command(*adb, "-s", serial, *identity)) != boot:
            raise RuntimeError("Unexpected Android boot identity")
        listener.close()
        if args.preflight:
            print("Isolated ADB transport and device identity verified")
            return
        sampler = asyncio.create_task(sample_android([*adb, "-s", serial], relay))
        flags = ["--skip-build"] if args.skip_build else []
        with (directory / "swift.log").open("x") as log:
            test = await asyncio.create_subprocess_exec("swift", "test", *flags, "--filter", "liveDesktopStress",
                                                        cwd=ROOT, env=env, start_new_session=True, stdout=log, stderr=log)
            code = await asyncio.wait_for(test.wait(), args.seconds + 300)
        if code or not (directory / "samples.csv").is_file():
            raise RuntimeError(f"Test failed. See {directory}/swift.log")
    finally:
        listener.close()
        await listener.wait_closed()
        collectors = [stats, sampler] if sampler else [stats]
        for task in collectors:
            task.cancel()
        results = await asyncio.gather(*collectors, return_exceptions=True)
        await stop(test, group=True)
        await stop(server)
        if await command(*target, "reverse", "--list") != before:
            raise RuntimeError("Unexpected change in original ADB reverse mappings")
    if await command(*target, "shell", "ps -A -o ARGS | grep '[c]om.genymobile.scrcpy.Server' | wc -l") != "0":
        raise RuntimeError("Unexpected scrcpy process after cleanup")
    for result in results:
        if isinstance(result, Exception) and not isinstance(result, asyncio.CancelledError):
            raise result
    if report(directory):
        raise SystemExit("Stress checks failed. Inspect report.html")
    print("Stress run finished", flush=True)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--transport", type=int, required=True)
    parser.add_argument("--seconds", type=int, default=720)
    parser.add_argument("--version", choices=("4.1", "5.1"), default="5.1")
    parser.add_argument("--natural", action="store_true", help="Use the existing Wi-Fi link without additional impairment")
    parser.add_argument("--preflight", action="store_true")
    parser.add_argument("--skip-build", action="store_true")
    opts = parser.parse_args()
    if not 100 <= opts.seconds <= 86400:
        parser.error("Duration must be 100 to 86400 seconds")
    directory = ROOT / "output" / "stress" / time.strftime("%Y%m%d-%H%M%S")
    directory.mkdir(parents=True, mode=0o700)
    (directory / "plan.json").write_text(json.dumps(plan(opts.seconds, opts.natural)))
    info = dict(version=opts.version, natural=opts.natural, profiles=PROFILES,
                burst=dict(period_s=6, duration_s=0.45, extra_rtt_ms=700))
    (directory / "conditions.json").write_text(json.dumps(info, indent=2))
    print(directory, flush=True)

    async def task():
        loop = asyncio.get_running_loop()
        for sig in (signal.SIGINT, signal.SIGTERM):
            loop.add_signal_handler(sig, asyncio.current_task().cancel)
        await run(opts, directory)
    asyncio.run(task())


if __name__ == "__main__":
    main()
