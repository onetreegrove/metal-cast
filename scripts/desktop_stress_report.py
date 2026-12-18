"""Summarize the live desktop test, also usable on a previous run directory."""
import csv
from itertools import groupby
import json
import math
from pathlib import Path
from statistics import median, mean
import sys

LABELS = dict(baseline="正常", weak="限速", severe="重度", bursts="短时阻塞", recovery="恢复")


def read(directory, name):
    with (directory / name).open() as file:
        return [{k: (v if k == "phase" else float(v) if v else None) for k, v in row.items()}
                for row in csv.DictReader(file)]


def percentile(values, pct):
    if not values:
        return None
    return round(sorted(values)[math.ceil(len(values) * pct / 100) - 1], 2)


def resource_ranges(samples, count=30):
    # Compare medians, not individual spikes. The production monitor separately
    # checks 21 equal-load samples over ten minutes and retired weak references.
    result = {}
    for key in ("rss_mib", "fd", "threads"):
        data = [s[key] for s in samples]
        first = median(data[:count])
        last = median(data[-count:])
        result[key] = dict(first=first, last=last, delta=round(last-first, 2), peak=max(data))
    return result


def android_growth(rows):
    # Match DesktopTrend's sustained-growth thresholds. Ignore incomplete
    # intervals and restarts, which invalidate the same-workload comparison.
    warnings = set()
    for end in range(20, len(rows)):
        history = rows[end-20:end+1]
        if history[-1]["sec"] - history[0]["sec"] > 630 or any(r["changed"] or r["servers"] != 2 for r in history):
            continue
        for key, threshold in (("rss_mib", 192), ("fd", 24), ("threads", 16)):
            delta = history[-1][key] - history[0][key]
            if delta >= threshold and sum(history[i][key] > history[i-4][key] for i in range(4, 21, 4)) >= 4:
                warnings.add("Android 编码进程持续增长 " + key)
    return sorted(warnings)


def summarize(directory):
    plan = json.loads((directory / "plan.json").read_text())
    samples, probes, wire = (read(directory, name) for name in ("samples.csv", "probes.csv", "wire.csv"))
    # Split using measured stage boundaries. Time origins differ between
    # the relay and the test, so correlate wire bytes by ordered phase.
    blocks = [(name, list(rows)) for name, rows in groupby(wire, lambda r: r["phase"]) if name in LABELS]
    if [name for name, _ in blocks] != [s["name"] for s in plan]:
        raise ValueError("Missing or out-of-order relay phases")
    if len(samples) != sum(s["seconds"] for s in plan):
        raise ValueError("Incomplete sample series")
    phases = []
    issues = []
    offset = 0
    base = samples[0]["sec"] - 1
    probe_index = 0
    for index, (stage, (name, path)) in enumerate(zip(plan, blocks), 1):
        label = f"第 {index} 阶段（{LABELS[name]}）"
        rows = samples[offset:offset + stage["seconds"]]
        start = samples[offset-1]["sec"] if offset else base
        offset += len(rows)
        if not all(row["phase"] == name for row in rows) or len(path) < 2:
            raise ValueError("Sample phase does not match relay")
        end = rows[-1]["sec"]
        echoes = []
        while probe_index < len(probes) and probes[probe_index]["sec"] <= end:
            probe = probes[probe_index]
            if probe["phase"] == name:
                echoes.append(probe)
            probe_index += 1
        rtt = [p["rtt_ms"] for p in echoes if p["rtt_ms"] is not None]
        rates = [r["front_bps"] for r in rows if r["front_bps"]]
        back = [r["back_bps"] for r in rows if r["back_bps"]]
        wire_mbps = (path[-1]["rx_bytes"]-path[0]["rx_bytes"])*8e-6/(path[-1]["sec"]-path[0]["sec"])
        block = dict(name=name, seconds=len(rows), probes=len(echoes), timeouts=len(echoes)-len(rtt),
                     rtt_p50_ms=percentile(rtt, 50), rtt_p95_ms=percentile(rtt, 95),
                     jitter_p95_ms=percentile([p["jitter_ms"] for p in echoes], 95),
                     min_percent=min(r["percent"] for r in rows), end_percent=rows[-1]["percent"],
                     min_front_bps=min(rates, default=None), min_back_bps=min(back, default=None),
                     max_front_bps=max(rates, default=None), max_back_bps=max(back, default=None),
                     front_mbps=round(mean(r["video_mbps"] for r in rows), 3),
                     wire_mbps=round(wire_mbps, 3), video_fps=round(mean(r["video_fps"] for r in rows), 1),
                     decode_fps=round(mean(r["decode_fps"] for r in rows), 1),
                     gap_max_ms=round(max(r["gap_ms"] for r in rows)),
                     gap_p95_ms=percentile([r["gap_ms"] for r in rows], 95))
        if not echoes or not rates or not back:
            issues.append(label + "缺少探测或服务端确认")
        if block["gap_max_ms"] >= 3000:
            issues.append(label + "滚动期间超过 3 秒未解码新画面")
        if name == "baseline" and (block["video_fps"] < 3 or not rtt):
            issues.append(label + "缺少前台运动画面或有效往返探测")
        if name == "severe":
            if not block["timeouts"] and (not rtt or max(rtt) < 250):
                issues.append(label + "未测到预期延迟")
            if not any(r["percent"] <= 50 and 0 < r["front_bps"] < samples[0]["front_bps"] and
                       0 < r["back_bps"] < samples[0]["back_bps"] for r in rows):
                issues.append(label + "未确认双窗降码率")
        if name == "recovery":
            for pct in (50, 90, 100):
                block[f"confirmed_{pct}_s"] = next((round(r["sec"]-start, 1) for r in rows if
                    r["percent"] >= pct and not r["limited"] and
                    r["front_bps"] >= samples[0]["front_bps"] * pct / 100 and
                    r["back_bps"] >= int(samples[0]["back_bps"] * pct / 100)), None)
            if len(rows) >= 120 and block["confirmed_90_s"] is None:
                issues.append(label + "双窗未确认回升至初始目标的 90%")
        phases.append(block)
    if any(s["warning"] for s in samples):
        issues.append("运行期间触发资源告警")
    result = dict(seconds=offset, resources=resource_ranges(samples), phases=phases, issues=issues)
    if "trend_samples" in samples[0]:
        result["trend_samples"] = max(r["trend_samples"] for r in samples)
        if offset >= 660 and result["trend_samples"] < 21:
            issues.append("资源监测未覆盖连续十分钟的相同负载")
    if (directory / "android.csv").exists():
        android = read(directory, "android.csv")
        result["android_samples"] = len(android)
        if android:
            result["android"] = resource_ranges(android, count=1)
            issues.extend(android_growth(android))
            if any(s["servers"] != 2 or s["changed"] for s in android):
                issues.append("Android 服务端数量或进程标识发生变化")
    return result, samples, probes


def html_report(summary, samples, probes):
    def fmt(value):
        return "—" if value is None else f"{value:g}"

    rows = []
    for phase in summary["phases"]:
        cells = [LABELS[phase["name"]]] + [fmt(phase.get(k)) for k in
            ("seconds", "rtt_p50_ms", "rtt_p95_ms", "timeouts", "min_percent", "end_percent", "front_mbps",
             "wire_mbps", "decode_fps", "gap_max_ms", "confirmed_90_s", "confirmed_100_s")]
        rows.append("<tr>" + "".join(f"<td>{v}</td>" for v in cells) + "</tr>")

    def counts(resources):
        parts = []
        for key, label in (("rss_mib", "RSS · MiB"), ("fd", "文件描述符"), ("threads", "线程")):
            r = resources[key]
            parts.append(f'<div>{label}<strong>{r["first"]:g} → {r["last"]:g}</strong>峰值 {r["peak"]:g}</div>')
        return "".join(parts)

    android = "<p>未采集 Android 进程计数。</p>"
    if "android" in summary:
        android = (f'<h2>Android 编码进程合计</h2><section>{counts(summary["android"])}</section>'
                   f'<p>每 30 秒一次，共 {summary["android_samples"]} 次有效读数。箭头表示首次和末次采样。</p>')
    start = samples[0]["sec"] - 1
    width = samples[-1]["sec"] - start

    def x(t):
        return (t-start)*1000/width

    def plot(label, series):
        limit = max((v for _, data in series for _, v in data if v is not None), default=0) or 1
        lines = []
        for (key, data), color in zip(series, ("#146b88", "#d66826")):
            # Preserve peaks on longer runs and break the line on missing observations.
            points = []
            for sec, val in data:
                if val is None:
                    if points and points[-1] != "":
                        points.append("")
                else:
                    op = "M" if not points or not points[-1] else "L"
                    points.append(f"{op}{x(sec):.2f},{90-val*84/limit:.1f}")
            lines.append(f'<path d="{"".join(points)}" stroke="{color}" fill="none" stroke-width="1.5"><title>{key}</title></path>')
        bands = []
        offset = 0
        for phase in summary["phases"]:
            left = x(samples[offset-1]["sec"]) if offset else 0
            offset += phase["seconds"]
            right = x(samples[offset-1]["sec"])
            name = phase["name"]
            fill = dict(weak="#fff2d6", severe="#ffe1dd", bursts="#eee9ff").get(name, "#edf6f6")
            bands.append(f'<rect x="{left:.2f}" width="{right-left:.2f}" height="90" fill="{fill}"><title>{LABELS[name]}</title></rect>')
        ticks = []
        for n in range(7):
            anchor = "start" if n == 0 else "end" if n == 6 else "middle"
            ticks.append(f'<text x="{n*1000/6:.1f}" y="106" fill="#526776" font-size="12" '
                         f'text-anchor="{anchor}">{n*width/6:.0f} s</text>')
        return f'<h3>{label} <small>峰值 {limit:.2f}</small></h3><svg viewBox="0 0 1000 110">{"".join(bands+lines+ticks)}</svg>'

    def series(key, src=samples, scale=1):
        return (key, [(r["sec"], r[key]*scale if r[key] is not None and (not key.endswith("_bps") or r[key]) else None) for r in src])

    message = " · ".join(summary["issues"]) or "压测指标检查通过"
    return f"""<!doctype html><html lang="zh-CN"><meta charset="utf-8"><title>MetalCast 双窗口链路压测</title>
<style>
body{{max-width:1100px;margin:32px auto;color:#162f42;font:14px/1.45 system-ui;padding:0 20px}}
h1{{font-size:26px}}small,p{{color:#526776}}section{{display:flex;gap:36px;margin:24px 0}}
strong{{display:block;font-size:23px}}table{{width:100%;border-collapse:collapse;font-variant-numeric:tabular-nums}}
td,th{{text-align:right;padding:6px;border-bottom:1px solid #e2e7ed}}svg{{width:100%}}h3{{margin-bottom:5px}}
</style><h1>MetalCast 双窗口链路压测 · {summary["seconds"]} 秒</h1>
<p>{message}</p>
<div style="overflow:auto"><table><tr><th>阶段</th><th>秒</th><th>RTT<br>P50</th><th>RTT<br>P95</th><th>超时</th>
<th>最低 %</th><th>末尾 %</th><th>视频</th><th>下行</th><th>解码<br>FPS</th><th>最长<br>帧龄</th><th>回到<br>90% 秒</th><th>回到<br>100% 秒</th></tr>
{"".join(rows)}</table></div>
<p>RTT 取控制通道有效响应，帧龄取轮询时距上次解码的时间，单位均为毫秒。视频为前台收包均速，下行为隔离 ADB 通道均速，单位均为 Mbps。恢复耗时取双窗服务端首次确认且解除前台限帧的采样点。破折号表示不适用或未达到。</p>
<p>横轴为完整测试时间。浅蓝为正常和恢复，黄为限速，红为重度，紫为短时阻塞。</p>
{plot("往返延迟 · ms", [series("rtt_ms", probes)])}
{plot("服务端确认目标 · Mbps · 蓝色为前台，橙色为后台", [series("front_bps", scale=1e-6), series("back_bps", scale=1e-6)])}
{plot("前台实际接收 · Mbps", [series("video_mbps")])}
{plot("前台解码 · FPS", [series("decode_fps")])}
<h2>Mac 测试进程</h2><section>{counts(summary["resources"])}</section>
<p>首尾各 30 秒中位数。进程计数用于发现增长趋势，单次结果无法排除慢速泄漏。</p>
{plot("常驻内存 · MiB", [series("rss_mib")])}{android}</html>"""


def report(directory):
    summary, samples, probes = summarize(directory)
    (directory / "summary.json").write_text(json.dumps(summary, ensure_ascii=False, indent=2) + "\n")
    (directory / "report.html").write_text(html_report(summary, samples, probes))
    print(directory / "report.html")
    for issue in summary["issues"]:
        print(issue)
    return bool(summary["issues"])


if __name__ == "__main__":
    sys.exit(report(Path(sys.argv[1])))
