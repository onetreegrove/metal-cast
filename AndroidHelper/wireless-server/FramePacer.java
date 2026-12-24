package com.genymobile.scrcpy.video;

/** One GL producer, one encoder and one feedback reader. All times except PTS are monotonic ms. */
public final class FramePacer {
    private static final int MAX_PENDING = 5;
    private final long[] pts = new long[MAX_PENDING];
    private final long[] started = new long[MAX_PENDING];
    private final boolean[] sent = new boolean[MAX_PENDING];
    private final int fps, ceiling, floor;
    private int count, audioPending, target, limit;
    private long nextFrameUs, nextAdjustment;
    private int peak, samples, severe, pcmDrops;
    private double baseline, average;
    private long pathStart, pathMin, pathMax;
    private int pathSamples;
    private boolean pressure;

    public FramePacer(float maxFps, int maximum) {
        fps = maxFps > 0 ? Math.min(60, Math.max(1, Math.round(maxFps))) : 60;
        ceiling = Math.min(8000000, maximum);
        floor = Math.min(384000, ceiling);
        target = Math.min(3000000, ceiling);
        limit = Math.min(30, fps);
    }

    public synchronized boolean reserveAudio(boolean opus) {
        // Compressed 20 ms packets have a little more headroom on long paths.
        if (audioPending >= (opus ? 9 : 6)) {
            if (!opus && pcmDrops < 2) {
                pcmDrops++;
            }
            return false;
        }
        audioPending++;
        return true;
    }

    public synchronized void receivedAudio() {
        if (audioPending > 0) {
            audioPending--;
        }
    }

    private void remove(int index) {
        --count;
        pts[index] = pts[count];
        started[index] = started[count];
        sent[index] = sent[count];
    }

    /** Never reissue credit for a frame already on the reliable stream, even after a long stall. */
    public synchronized long reserve(long now, long ptsUs) {
        long nowUs = now * 1000;
        if (nowUs < nextFrameUs) {
            return (nextFrameUs - nowUs + 999) / 1000;
        }
        // Some codecs consume inputs without producing an output, especially around rotations.
        for (int i = count - 1; i >= 0; --i) {
            if (!sent[i] && now - started[i] >= 500) {
                remove(i);
            }
        }
        // Keep enough frames in flight for the path's fixed latency, up to a hard five.
        int window = Math.min(MAX_PENDING, Math.max(2, (int) Math.ceil(limit * (baseline + 30) / 1000)));
        if (count >= Math.max(window, limit > 15 ? 3 : 2)) {
            long oldest = now;
            for (int i = 0; i < count; ++i) {
                oldest = Math.min(oldest, started[i]);
            }
            if (now - oldest >= 500 && now >= nextAdjustment) {
                decrease(now, true);
            }
            return now - oldest >= 250 ? 20 : 4;
        }
        pts[count] = ptsUs;
        started[count] = now;
        sent[count++] = false;
        nextFrameUs = Math.max(nextFrameUs, nowUs - 4000) + 1000000 / limit;
        return 0;
    }

    public synchronized void resetEncoder() {
        for (int i = count - 1; i >= 0; --i) {
            if (!sent[i]) {
                remove(i);
            }
        }
    }

    /** Match output to its GL timestamp. Do not consume a different frame's credit. */
    public synchronized void encoded(long ptsUs, long now) {
        for (int i = 0; i < count; ++i) {
            if (pts[i] == ptsUs) {
                sent[i] = true;
                return;
            }
        }
        // A late or retimestamped vendor output must still be sent (it can be a reference).
        // Only replace an unencoded reservation, and measure this packet from encoder output.
        int slot = -1;
        for (int i = 0; i < count; ++i) {
            if (!sent[i] && (slot < 0 || started[i] < started[slot])) {
                slot = i;
            }
        }
        if (slot < 0 && count < MAX_PENDING) {
            slot = count++;
        }
        if (slot >= 0) {
            pts[slot] = ptsUs;
            started[slot] = now;
            sent[slot] = true;
        }
    }

    public synchronized void received(long ptsUs, long now) {
        for (int i = 0; i < count; ++i) {
            if (sent[i] && pts[i] == ptsUs) {
                long delay = Math.max(1, now - started[i]);
                remove(i);
                peak = Math.max(peak, (int) Math.min(delay, 65535));
                update(delay, now);
                return;
            }
        }
        // Duplicate/stale receipts cannot release a newer frame.
    }

    // A route change can increase fixed latency permanently. Require a quiet
    // two-second window at reduced bitrate. A saturated high-rate FIFO can
    // also produce very regular ACKs and must not redefine normal latency.
    private void observePath(long delay, long now) {
        if (pathSamples == 0 || now - pathStart > 3000) {
            pathStart = now;
            pathMin = pathMax = delay;
            pathSamples = 0;
        }
        pathMin = Math.min(pathMin, delay);
        pathMax = Math.max(pathMax, delay);
        pathSamples++;
        if (now - pathStart >= 2000) {
            if (target <= 1000000 && pathSamples >= 12 && pathMax <= 200 && pathMax - pathMin <= 12) {
                baseline = pathMin;
            }
            pathSamples = 0;
        }
    }

    private void update(long delay, long now) {
        // Fast downward tracking, slow upward drift. Don't learn a stall as normal latency.
        double sample = Math.min(delay, 200);
        if (baseline == 0 || sample < baseline) {
            baseline = sample;
        } else {
            baseline += Math.min(0.01, (sample - baseline) / 2048);
        }
        observePath(delay, now);
        average = average == 0 ? sample : average + (Math.min(delay, 500) - average) / 5;
        if (pressure || now < nextAdjustment) {
            return;
        }
        if (delay >= 250 && delay >= baseline + 80) {
            severe++;
        }
        if (delay >= 500 || severe >= 2) {
            decrease(now, true);
        } else if (++samples >= Math.max(4, Math.min(12, limit / 2))) {
            double excess = average - baseline;
            // Raw stereo can consume most of a narrow link. Only back off if
            // repeated audio drops coincide with a growing video queue.
            if (excess >= 45) {
                decrease(now, false);
            } else if (pcmDrops >= 2 && excess > 15) {
                target = Math.max(floor, target * 3 / 4);
                reset(now + 500);
            } else {
                if (excess <= 15) {
                    target = Math.min(ceiling, target + Math.max(128000, target / 6));
                    limit = Math.min(fps, limit + 6);
                }
                reset(now + 500);
            }
        }
    }

    private void decrease(long now, boolean severeDelay) {
        target = Math.max(floor, severeDelay ? target / 2 : target * 3 / 4);
        if (target <= 1000000) {
            limit = Math.min(limit, 15);
        } else if (severeDelay) {
            limit = Math.min(limit, 24);
        }
        reset(now + (severeDelay ? 300 : 500));
    }

    private void reset(long until) {
        samples = severe = pcmDrops = 0;
        nextAdjustment = until;
    }

    public synchronized void memory(long availableKB) {
        if (availableKB > 0 && availableKB < 192 * 1024) {
            pressure = true;
            limit = Math.min(8, fps);
            target = floor;
            reset(0);
        } else if (availableKB > 320 * 1024) {
            pressure = false;
        }
    }

    public synchronized int bitrate() {
        return target;
    }

    public synchronized long report() {
        int lastPeak = peak;
        peak = 0;
        return 0x804d430100000000L | ((long) lastPeak << 16) | (count << 8) | limit;
    }
}
