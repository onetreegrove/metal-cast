package com.genymobile.scrcpy.video;

public final class FramePacerTest {
    private static void steadyAndStalled() {
        FramePacer flow = new FramePacer(60);
        for (int i = 0; i < 5; i++) {
            assert flow.reserve(i * 34) == 0;
            assert flow.reserve(i * 34 + 10) > 0;
        }
        assert flow.reserve(170) > 0;
        assert flow.reserve(1135) > 0;
        assert flow.reserve(1136) == 0;
        assert flow.reserve(1300) > 0 && flow.reserve(2135) > 0;
        assert flow.reserve(2136) == 0;
        assert flow.bitrate(4000000) == 800000;

        FramePacer low = new FramePacer(5);
        assert low.reserve(0) == 0 && low.reserve(199) > 0;
        assert low.reserve(200) == 0 && low.reserve(400) == 0;
        assert low.reserve(1001) > 0 && low.reserve(1400) == 0;
        assert low.reserve(1600) > 0 && low.reserve(2399) > 0;
        assert low.reserve(2400) == 0;
    }

    private static void jitter() {
        FramePacer flow = new FramePacer(30);
        int frames = 0;
        // Delay every wakeup slightly. Resetting the clock at each submission
        // would lose several frames per second on this scheduler.
        for (int ms = 0; ms < 10000; ms += 5) {
            if (flow.reserve(ms) == 0) {
                flow.received(ms);
                frames++;
            }
        }
        assert frames >= 299 && frames <= 300 : frames;
        assert flow.reserve(20000) == 0;
        assert flow.reserve(20010) > 0;
        flow.received(20280);
        assert flow.bitrate(4000000) == 4000000;
        for (int i = 0; i < 11; ++i) {
            long now = 21000 + i * 60;
            assert flow.reserve(now) == 0;
            flow.received(now + 40);
        }
        assert flow.bitrate(4000000) == 4000000;
    }

    private static void groupedReceipts() {
        FramePacer flow = new FramePacer(30);
        // 30 fps sustained, five acknowledgements return together per burst.
        // Only the oldest frame in each group crosses the slow threshold.
        for (int batch = 0; batch < 30; batch++) {
            long start = batch * 170;
            for (int i = 0; i < 5; ++i) {
                assert flow.reserve(start + i * 34) == 0;
            }
            for (int i = 0; i < 5; ++i) {
                flow.received(start + 165);
            }
        }
        assert flow.bitrate(4000000) == 4000000;
    }

    private static void congestion() {
        FramePacer flow = new FramePacer(30);
        for (int i = 0; i < 12; i++) {
            assert flow.reserve(i * 200) == 0;
            flow.received(i * 200 + 170);
        }
        assert flow.bitrate(4000000) == 3200000;
        for (int i = 0; i < 3; i++) {
            assert flow.reserve(3000 + i * 300) == 0;
            flow.received(3280 + i * 300);
        }
        assert flow.bitrate(4000000) == 1600000;
        flow.memory(90000);
        assert flow.bitrate(4000000) == 800000;
        assert flow.bitrate(100000) == 100000;
        assert flow.reserve(5000) == 0;
        flow.received(5050);
        flow.memory(240000);
        assert flow.reserve(5101) > 0;
        flow.memory(400000);
        for (int i = 0; i < 12; ++i) {
            long now = 6000 + i * 80;
            assert flow.reserve(now) == 0;
            flow.received(now + 40);
        }
        assert flow.bitrate(4000000) == 1200000;
        assert flow.reserve(8000) == 0;
        flow.setPaused(true);
        assert flow.reserve(9000) > 0;
        flow.received(9001);
        flow.setPaused(false);
        assert flow.reserve(9002) == 0;
    }

    public static void main(String[] args) {
        steadyAndStalled();
        jitter();
        groupedReceipts();
        congestion();
    }
}
