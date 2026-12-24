package com.genymobile.scrcpy.video;

public final class FramePacerTest {
    private static long submit(FramePacer flow, long now) {
        long wait = flow.reserve(now, now * 1000);
        if (wait == 0) {
            flow.encoded(now * 1000, now);
        }
        return wait;
    }

    private static void steadyAndStalled() {
        FramePacer flow = new FramePacer(60);
        for (int i = 0; i < 5; i++) {
            assert submit(flow, i * 34) == 0;
            assert submit(flow, i * 34 + 10) > 0;
        }
        for (int now = 170; now < 8000; now += 10) {
            assert submit(flow, now) > 0;
        }
        assert flow.bitrate(4000000) == 800000;
        flow.received(8001);
        assert submit(flow, 8002) == 0 && submit(flow, 8100) > 0;

        FramePacer low = new FramePacer(5);
        assert submit(low, 0) == 0 && submit(low, 199) > 0;
        assert submit(low, 200) == 0 && submit(low, 400) == 0;
        assert submit(low, 1400) > 0;
        low.received(1500);
        assert submit(low, 1501) == 0;
    }

    private static void droppedInputs() {
        FramePacer flow = new FramePacer(30);
        assert flow.reserve(0, 0) == 0;
        assert flow.reserve(34, 34) == 0;
        // Leave these two reservations unencoded. A FIFO of inputs would
        // report 158 ms instead of 90 ms and keep lowering the frame rate.
        for (int i = 2; i < 300; i++) {
            int now = i * 34;
            if (i >= 5) {
                flow.received(now - 12);
            }
            assert submit(flow, now) == 0 : i;
        }
        assert flow.bitrate(4000000) == 4000000;
        FramePacer stuck = new FramePacer(30);
        for (int i = 0; i < 5; i++) {
            assert stuck.reserve(i * 34, i) == 0;
        }
        assert stuck.reserve(499, 500) > 0 && stuck.reserve(500, 501) == 0;
        stuck.resetEncoder();
        assert submit(stuck, 551) == 0;
    }

    private static void jitter() {
        FramePacer flow = new FramePacer(30);
        int frames = 0;
        // Delay every wakeup slightly. Resetting the clock at each submission
        // would lose several frames per second on this scheduler.
        for (int ms = 0; ms < 10000; ms += 5) {
            if (submit(flow, ms) == 0) {
                flow.received(ms);
                frames++;
            }
        }
        assert frames >= 299 && frames <= 300 : frames;
        assert submit(flow, 20000) == 0;
        assert submit(flow, 20010) > 0;
        flow.received(20280);
        assert flow.bitrate(4000000) == 4000000;
        for (int i = 0; i < 11; ++i) {
            long now = 21000 + i * 60;
            assert submit(flow, now) == 0;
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
                assert submit(flow, start + i * 34) == 0;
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
            assert submit(flow, i * 200) == 0;
            flow.received(i * 200 + 170);
        }
        assert flow.bitrate(4000000) == 3200000;
        for (int i = 0; i < 3; i++) {
            assert submit(flow, 3000 + i * 300) == 0;
            flow.received(3280 + i * 300);
        }
        assert flow.bitrate(4000000) == 1600000;
        flow.memory(90000);
        assert flow.bitrate(4000000) == 800000;
        assert flow.bitrate(100000) == 100000;
        assert submit(flow, 5000) == 0;
        flow.received(5050);
        flow.memory(240000);
        assert submit(flow, 5101) > 0;
        flow.memory(400000);
        for (int i = 0; i < 12; ++i) {
            long now = 6000 + i * 80;
            assert submit(flow, now) == 0;
            flow.received(now + 40);
        }
        assert flow.bitrate(4000000) == 1200000;
        assert submit(flow, 8000) == 0;
        flow.setPaused(true);
        assert submit(flow, 9000) > 0;
        flow.received(9001);
        flow.setPaused(false);
        assert submit(flow, 9002) == 0;
    }

    public static void main(String[] args) {
        steadyAndStalled();
        droppedInputs();
        jitter();
        groupedReceipts();
        congestion();
    }
}
