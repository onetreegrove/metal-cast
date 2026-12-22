package com.genymobile.scrcpy.util;

import java.io.FileDescriptor;
import java.nio.ByteBuffer;

// Test-only sink for Streamer. Never included in the D8 input.
public final class IO {
    public static final ByteBuffer bytes = ByteBuffer.allocate(128 * 1024);
    public static int writes;

    public static void writeFully(FileDescriptor fd, ByteBuffer from) {
        bytes.put(from);
        writes++;
    }
}
