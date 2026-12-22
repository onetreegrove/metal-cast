package com.genymobile.scrcpy.device;

import com.genymobile.scrcpy.audio.AudioCodec;
import com.genymobile.scrcpy.util.IO;
import java.io.IOException;
import java.nio.ByteBuffer;

public final class StreamerTest {
    public static void main(String[] args) throws IOException {
        Streamer stream = new Streamer(null, AudioCodec.RAW, true, true);
        for (int size : new int[] {4096, 65524, 65525, 90000, 0, 9}) {
            IO.bytes.clear();
            IO.writes = 0;
            ByteBuffer payload = ByteBuffer.allocateDirect(size + 8);
            for (int i = 0; i < size; i++) {
                payload.put(i + 3, (byte) i);
            }
            payload.position(3).limit(3 + size);
            boolean config = size == 9;
            stream.writePacket(payload.asReadOnlyBuffer(), 321, config, true);
            assert IO.writes == (size <= 65524 ? 1 : 2);
            IO.bytes.flip();
            assert IO.bytes.getLong() == (config ? 1L << 62 : (1L << 61) | 321);
            assert IO.bytes.getInt() == size;
            assert IO.bytes.remaining() == size;
            for (int i = 0; i < size; i++) {
                assert IO.bytes.get() == (byte) i;
            }
        }
        IO.bytes.clear();
        stream.writeSessionMeta(720, 1612, false);
        IO.bytes.flip();
        assert IO.bytes.remaining() == 12 && IO.bytes.getInt() == Integer.MIN_VALUE;
        assert IO.bytes.getInt() == 720 && IO.bytes.getInt() == 1612;
    }
}
