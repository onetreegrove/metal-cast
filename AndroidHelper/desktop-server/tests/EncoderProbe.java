package com.justonetree.metalcast.test;

import android.media.MediaCodec;
import android.media.MediaCodecInfo;
import android.media.MediaFormat;
import android.opengl.EGL14;
import android.opengl.EGLConfig;
import android.opengl.EGLContext;
import android.opengl.EGLDisplay;
import android.opengl.EGLExt;
import android.opengl.EGLSurface;
import android.opengl.GLES20;
import android.view.Surface;

import java.util.Arrays;
import java.util.concurrent.locks.LockSupport;

/** Standalone offscreen benchmark. No display capture, input, window or settings access. */
public final class EncoderProbe {
    private static final int WIDTH = 720, HEIGHT = 1280, FPS = 60, COUNT = FPS * 7;
    private static final long[] delays = new long[COUNT];
    private static int frames;
    private static long first, last;

    public static void main(String[] args) throws Exception {
        MediaFormat format = MediaFormat.createVideoFormat("video/avc", WIDTH, HEIGHT);
        format.setInteger(MediaFormat.KEY_COLOR_FORMAT, MediaCodecInfo.CodecCapabilities.COLOR_FormatSurface);
        format.setInteger(MediaFormat.KEY_BIT_RATE, 16000000);
        format.setInteger(MediaFormat.KEY_FRAME_RATE, FPS);
        format.setInteger(MediaFormat.KEY_I_FRAME_INTERVAL, 10);
        format.setInteger(MediaFormat.KEY_PRIORITY, 0);
        format.setInteger(MediaFormat.KEY_LATENCY, 0);
        format.setInteger(MediaFormat.KEY_MAX_B_FRAMES, 0);
        MediaCodec codec = MediaCodec.createEncoderByType("video/avc");
        try {
            System.out.println("codec=" + codec.getName() + " hardware=" + codec.getCodecInfo().isHardwareAccelerated());
            codec.configure(format, null, null, MediaCodec.CONFIGURE_FLAG_ENCODE);
            Surface surface = codec.createInputSurface();
            try {
                codec.start();
                draw(codec, surface);
            } finally {
                surface.release();
            }
        } finally {
            codec.release();
        }
        if (frames < 2) throw new IllegalStateException("No continuous output");
        Arrays.sort(delays, 0, frames);
        System.out.println("720x1280 frames=" + frames + "/" + COUNT + " fps=" + (frames - 1) * 1e9 / (last - first)
                + " median_us=" + delays[frames / 2] + " p95_us=" + delays[(frames * 95 - 1) / 100]);
    }

    private static void draw(MediaCodec codec, Surface surface) {
        EGLDisplay display = EGL14.eglGetDisplay(EGL14.EGL_DEFAULT_DISPLAY);
        if (!EGL14.eglInitialize(display, null, 0, null, 0)) throw new IllegalStateException("EGL initialization");
        EGLConfig[] configs = new EGLConfig[1];
        int[] attributes = {EGL14.EGL_RENDERABLE_TYPE, EGL14.EGL_OPENGL_ES2_BIT, EGL14.EGL_RED_SIZE, 8,
                EGL14.EGL_GREEN_SIZE, 8, EGL14.EGL_BLUE_SIZE, 8, 0x3142 /* EGL_RECORDABLE_ANDROID */, 1, EGL14.EGL_NONE};
        int[] count = new int[1];
        EGL14.eglChooseConfig(display, attributes, 0, configs, 0, 1, count, 0);
        if (count[0] == 0) throw new IllegalStateException("No recordable EGL config");
        EGLContext context = EGL14.eglCreateContext(display, configs[0], EGL14.EGL_NO_CONTEXT,
                new int[]{EGL14.EGL_CONTEXT_CLIENT_VERSION, 2, EGL14.EGL_NONE}, 0);
        EGLSurface sink = EGL14.eglCreateWindowSurface(display, configs[0], surface, new int[]{EGL14.EGL_NONE}, 0);
        try {
            if (!EGL14.eglMakeCurrent(display, sink, sink, context)) throw new IllegalStateException("EGL context");
            MediaCodec.BufferInfo info = new MediaCodec.BufferInfo();
            long start = System.nanoTime();
            for (int i = 0; i < COUNT; i++) {
                long target = start + i * 1000000000L / FPS;
                while (System.nanoTime() < target) LockSupport.parkNanos(target - System.nanoTime());
                GLES20.glDisable(GLES20.GL_SCISSOR_TEST);
                GLES20.glClearColor(0.12f, 0.14f, 0.18f, 1f);
                GLES20.glClear(GLES20.GL_COLOR_BUFFER_BIT);
                GLES20.glEnable(GLES20.GL_SCISSOR_TEST);
                GLES20.glScissor((i * 9) % WIDTH, 0, 64, HEIGHT);
                GLES20.glClearColor(0.1f, 0.8f, 0.5f, 1f);
                GLES20.glClear(GLES20.GL_COLOR_BUFFER_BIT);
                EGLExt.eglPresentationTimeANDROID(display, sink, System.nanoTime());
                if (!EGL14.eglSwapBuffers(display, sink)) throw new IllegalStateException("EGL swap");
                drain(codec, info, Math.min(12000, Math.max(0, (target + 15000000 - System.nanoTime()) / 1000)));
            }
            codec.signalEndOfInputStream();
            while (System.nanoTime() - start < 10000000000L && !drain(codec, info, 30000)) { }
        } finally {
            EGL14.eglMakeCurrent(display, EGL14.EGL_NO_SURFACE, EGL14.EGL_NO_SURFACE, EGL14.EGL_NO_CONTEXT);
            EGL14.eglDestroySurface(display, sink);
            EGL14.eglDestroyContext(display, context);
            EGL14.eglTerminate(display);
        }
    }

    private static boolean drain(MediaCodec codec, MediaCodec.BufferInfo info, long waitUs) {
        for (;;) {
            int index = codec.dequeueOutputBuffer(info, waitUs);
            if (index == MediaCodec.INFO_TRY_AGAIN_LATER) return false;
            if (index < 0) continue;
            if (info.size > 0 && (info.flags & MediaCodec.BUFFER_FLAG_CODEC_CONFIG) == 0 && frames < COUNT) {
                last = System.nanoTime();
                if (frames == 0) first = last;
                delays[frames++] = last / 1000 - info.presentationTimeUs;
            }
            codec.releaseOutputBuffer(index, false);
            if ((info.flags & MediaCodec.BUFFER_FLAG_END_OF_STREAM) != 0) return true;
            waitUs = 0;
        }
    }
}
