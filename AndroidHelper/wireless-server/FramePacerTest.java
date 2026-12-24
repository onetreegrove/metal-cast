package com.genymobile.scrcpy.video;

import java.util.ArrayDeque;

public final class FramePacerTest {
    private static final class Packet {
        final long pts, due;
        Packet(long pts, long due) { this.pts = pts; this.due = due; }
    }

    // One 60 Hz source, one scheduled GL callback. Delay includes serialization on
    // the simulated link. A skipped encoder output will never produce a receipt.
    private static void simulate(int maxFps, int delay, boolean skip, boolean bandwidthDrop) {
        FramePacer flow = new FramePacer(maxFps, 8000000);
        ArrayDeque<Packet> arrivals = new ArrayDeque<>();
        long available = 0, wake = -1;
        int fps = 30, rate = flow.bitrate(), frames = 0, display = 0;
        for (long now = 0; now < 30000; now++) {
            while (!arrivals.isEmpty() && arrivals.peekFirst().due <= now) {
                flow.received(arrivals.removeFirst().pts, now);
            }
            if (now >= Math.round(display * 1000.0 / 60)) {
                display++;
                if (wake < 0) {
                    wake = now;
                }
            }
            if (now == wake) {
                long pts = now * 1000;
                long wait = flow.reserve(now, pts);
                wake = wait == 0 ? -1 : now + wait;
                if (wait == 0 && skip && now >= 10000) {
                    skip = false;
                } else if (wait == 0) {
                    flow.encoded(pts, now);
                    frames++;
                    int kbps = now >= 6000 && now < 16000 ? 2000 : 18000;
                    available = Math.max(now, available) + (bandwidthDrop ? Math.round((double) rate / fps / kbps) : 0);
                    arrivals.addLast(new Packet(pts, available + delay));
                    assert arrivals.size() <= 5;
                }
            }
            if (now % 1000 == 999) {
                long report = flow.report();
                fps = (int) (report & 255);
                rate = flow.bitrate();
                assert (report >> 16 & 65535) < 500;
                if (!bandwidthDrop) {
                    assert (report >> 16 & 65535) == delay;
                }
                if (bandwidthDrop && now == 11999) {
                    assert rate <= 2500000 && frames >= 20 : rate + " / " + frames;
                }
                if (now >= 24999) {
                    assert frames >= Math.min(maxFps, 5000 / delay) - 2 : frames;
                    assert rate == 8000000 : rate;
                }
                frames = 0;
            }
        }
    }

    // Model a shared 2 Mbps FIFO with a fixed 40 ms path. A negative PTS
    // denotes audio. The ideal encoder spends target bitrate / cap per frame.
    private static void sharedLink(boolean opus) {
        FramePacer flow = new FramePacer(60, 8000000);
        ArrayDeque<Packet> arrivals = new ArrayDeque<>();
        int samples = opus ? 960 : 1024;
        int audioBits = opus ? 128000 * samples / 48000 : samples * 32;
        int audio = 0, display = 0, frames = 0, drops = 0, fps = 30, rate = flow.bitrate();
        double available = 0;
        long wake = -1;
        for (int now = 0; now < 30000; now++) {
            while (!arrivals.isEmpty() && arrivals.peekFirst().due <= now) {
                Packet packet = arrivals.removeFirst();
                if (packet.pts < 0) {
                    flow.receivedAudio();
                } else {
                    flow.received(packet.pts, now);
                }
            }
            if (now >= Math.round(audio * samples / 48.0)) {
                audio++;
                if (flow.reserveAudio(opus)) {
                    available = Math.max(available, now) + (audioBits + 96) / 2000.0;
                    arrivals.addLast(new Packet(-1, (long) Math.ceil(available + 40)));
                } else if (now >= 20000) {
                    drops++;
                }
            }
            if (now >= Math.round(display * 1000.0 / 60)) {
                display++;
                if (wake < 0) {
                    wake = now;
                }
            }
            if (now == wake) {
                long wait = flow.reserve(now, now);
                wake = wait == 0 ? -1 : now + wait;
                if (wait == 0) {
                    flow.encoded(now, now);
                    available = Math.max(available, now) + ((double) rate / fps + 96) / 2000;
                    arrivals.addLast(new Packet(now, (long) Math.ceil(available + 40)));
                    if (now >= 20000) {
                        frames++;
                    }
                }
            }
            if (now % 1000 == 999) {
                fps = (int) (flow.report() & 255);
                rate = flow.bitrate();
            }
        }
        assert drops < 10 && frames >= (opus ? 400 : 220) : drops + " audio drops / " + frames + " frames";
    }

    private static void pathChange() {
        FramePacer flow = new FramePacer(60, 8000000);
        ArrayDeque<Packet> arrivals = new ArrayDeque<>();
        int recovered = 0;
        for (int now = 0; now < 24000; now++) {
            while (!arrivals.isEmpty() && arrivals.peekFirst().due <= now) {
                flow.received(arrivals.removeFirst().pts, now);
            }
            if (flow.reserve(now, now) == 0) {
                flow.encoded(now, now);
                arrivals.addLast(new Packet(now, now + (now < 4000 ? 35 : 130 + now % 5)));
                if (now >= 22000) {
                    recovered++;
                }
            }
        }
        assert recovered >= 70 && flow.bitrate() >= 6000000 : recovered + " frames / " + flow.bitrate();
    }

    private static void reorder() {
        FramePacer flow = new FramePacer(30, 8000000);
        assert flow.reserve(0, 10) == 0;
        assert flow.reserve(34, 20) == 0;
        flow.encoded(20, 35);
        flow.encoded(10, 36);
        flow.received(20, 84);
        assert (flow.report() >> 16 & 65535) == 50;
        flow.received(20, 96);
        flow.received(10, 110);
        long report = flow.report();
        assert (report >> 16 & 65535) == 110 && (report >> 8 & 255) == 0;
    }

    private static void stall() {
        FramePacer flow = new FramePacer(60, 8000000);
        int granted = 0;
        for (long time = 0; time <= 8000; time++) {
            if (flow.reserve(time, time) == 0) {
                flow.encoded(time, time);
                granted++;
            }
        }
        assert granted == 3 && flow.bitrate() == 384000;
        flow.received(0, 8001);
        flow.received(0, 8002); // duplicate
        flow.received(999, 8003); // unknown
        long report = flow.report();
        assert (report >> 16 & 65535) == 8001 && (report >> 8 & 255) == 2;

        FramePacer encoder = new FramePacer(30, 8000000);
        assert encoder.reserve(0, 10) == 0;
        assert encoder.reserve(34, 20) == 0;
        assert encoder.reserve(68, 30) == 0;
        encoder.encoded(30, 70);
        encoder.received(30, 108);
        assert (encoder.report() >> 16 & 65535) == 40;
        assert encoder.reserve(550, 40) == 0;
        encoder.encoded(40, 551);
        encoder.resetEncoder();
        assert (encoder.report() >> 8 & 255) == 1;
    }

    public static void main(String[] args) {
        simulate(60, 40, false, true);
        simulate(30, 90, true, false);
        simulate(60, 129, false, false);
        simulate(60, 130, false, false);
        stall();
        reorder();
        pathChange();
        for (boolean opus : new boolean[]{false, true}) {
            sharedLink(opus);
            FramePacer audio = new FramePacer(60, 8000000);
            for (int i = 0; i < (opus ? 9 : 6); i++) {
                assert audio.reserveAudio(opus);
            }
            assert !audio.reserveAudio(opus);
            audio.receivedAudio();
            assert audio.reserveAudio(opus) && !audio.reserveAudio(opus);
        }
        FramePacer low = new FramePacer(12, 200000);
        low.memory(100000);
        assert (low.report() & 255) == 8 && low.bitrate() == 200000;
        low.memory(400000);
        for (long t = 0; t < 5000; t += 130) {
            assert low.reserve(t, t) == 0;
            low.encoded(t, t);
            low.received(t, t + 30);
        }
        assert (low.report() & 255) == 12 && low.bitrate() == 200000;
    }
}
