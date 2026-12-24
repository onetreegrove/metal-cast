package com.genymobile.scrcpy.video;

/**
 * One per MuMu video socket. Only submit a texture to MediaCodec if the
 * client has room for it. Dropping raw textures preserves inter-frame references.
 * Use monotonic milliseconds for scheduling and microseconds for codec PTS.
 */
public final class FramePacer {
    private static final int MAX_PENDING = 5;
    private static final int ENCODE_TIMEOUT_MS = 500;
    private final long[] inputPts = new long[MAX_PENDING];
    private final long[] inputTimes = new long[MAX_PENDING];
    private int inputs;
    private final long[] pending = new long[MAX_PENDING];
    private final int fps;
    private final int window;
    private int head, count;
    private int percent = 100;
    private long nextFrameUs, nextAdjustment;
    private int samples, slow, severe;
    private boolean pressure, paused;

    public FramePacer(float maximum) {
        fps = maximum > 0 ? Math.min(30, Math.max(1, Math.round(maximum))) : 30;
        // Cover about 150 ms of capture + encode + transport, bounded even on a stall.
        window = Math.max(3, (fps * 150 + 999) / 1000);
    }

    public synchronized void setPaused(boolean value) {
        paused = value;
        if (value) {
            resetEncoder();
            nextFrameUs = nextAdjustment = 0;
            resetSamples();
        }
    }

    public synchronized boolean paused() {
        return paused;
    }

    // A positive result means retry the latest texture, without queueing another.
    public synchronized long reserve(long now, long ptsUs) {
        if (paused) {
            return 100;
        }
        long nowUs = now * 1000;
        if (nowUs < nextFrameUs) {
            return (nextFrameUs - nowUs + 999) / 1000;
        }
        for (int i = inputs - 1; i >= 0; --i) {
            if (now - inputTimes[i] >= ENCODE_TIMEOUT_MS) {
                removeInput(i);
            }
        }
        if (count + inputs >= window) {
            // Only unsent codec inputs expire. Never add probes to a blocked ADB stream.
            long age = count == 0 ? 0 : now - pending[head];
            if (age >= 1000) {
                percent = 20;
                nextAdjustment = now + 600;
                resetSamples();
            }
            return age < 160 ? 4 : 20;
        }
        inputPts[inputs] = ptsUs;
        inputTimes[inputs++] = now;
        // Shed bitrate first. Preserve motion through a temporary burst of slow ACKs.
        int limit = pressure ? 8 : percent <= 20 ? 15 : percent <= 35 ? 24 : 30;
        long periodUs = 1000000 / Math.min(fps, limit);
        // Keep fractional periods and compensate for timer jitter, but never
        // accumulate enough time credit to burst after a stall or a static screen.
        nextFrameUs = Math.max(nextFrameUs, nowUs - 4000) + periodUs;
        return 0;
    }

    private void removeInput(int index) {
        --inputs;
        inputPts[index] = inputPts[inputs];
        inputTimes[index] = inputTimes[inputs];
    }

    public synchronized void resetEncoder() {
        inputs = 0;
    }

    // MuMu uses one-byte ACKs. Enqueue in actual socket write order, so
    // a skipped or reordered codec input cannot shift later delay samples.
    public synchronized void encoded(long ptsUs, long now) {
        long start = now;
        int oldest = -1;
        for (int i = 0; i < inputs; ++i) {
            if (inputPts[i] == ptsUs) {
                start = inputTimes[i];
                removeInput(i);
                oldest = -1;
                break;
            }
            if (oldest < 0 || inputTimes[i] < inputTimes[oldest]) {
                oldest = i;
            }
        }
        // A device may rewrite timestamps. Use output time if no input matches.
        if (oldest >= 0) {
            removeInput(oldest);
        }
        if (count < window) {
            pending[(head + count++) % window] = start;
        }
    }

    public synchronized void received(long now) {
        if (count == 0) {
            return;
        }
        long delay = now - pending[head];
        head = (head + 1) % window;
        count--;
        if (paused || pressure || now < nextAdjustment) {
            return;
        }

        // Wi-Fi may deliver several ACKs at once. Count the proportion of slow
        // samples over more than a full window instead of reacting to one spike.
        samples++;
        if (delay >= 150) {
            slow++;
        }
        if (delay >= 250) {
            severe++;
        }
        if (severe >= 3 || delay >= 1000) {
            percent = Math.max(20, percent / 2);
        } else if (samples < Math.min(12, Math.max(6, fps))) {
            return;
        } else if (slow * 2 >= samples) {
            percent = Math.max(20, percent - 20);
        } else if (slow <= 1) {
            percent = Math.min(100, percent + 10);
        }
        resetSamples();
        nextAdjustment = now + 600;
    }

    private void resetSamples() {
        samples = slow = severe = 0;
    }

    public synchronized void memory(long availableKB) {
        if (availableKB > 0 && availableKB < 192 * 1024) {
            pressure = true;
            percent = 20;
            resetSamples();
        } else if (availableKB > 320 * 1024) {
            pressure = false;
        }
    }

    public synchronized int bitrate(int maximum) {
        return Math.min(maximum, Math.max(256000, (int) ((long) maximum * percent / 100)));
    }
}
