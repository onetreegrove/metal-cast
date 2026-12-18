package com.justonetree.metalcast.touchprobe;

import android.app.Activity;
import android.graphics.Canvas;
import android.graphics.Color;
import android.graphics.Paint;
import android.os.Bundle;
import android.os.SystemClock;
import android.util.Log;
import android.view.MotionEvent;
import android.view.View;

// The center pixel changes only on a completed click, never on hover or a new keyframe.
public final class Probe extends Activity {
    @Override protected void onCreate(Bundle state) {
        super.onCreate(state);
        final boolean standalone = getIntent().getBooleanExtra("refresh", false);
        View pad = new View(this) {
            private final Paint paint = new Paint();
            private int marker = -1;
            private long start;
            private int frame;

            private void animateProbe() {
                start = SystemClock.uptimeMillis();
                frame = 0;
                postInvalidateOnAnimation();
            }

            @Override protected void onAttachedToWindow() {
                super.onAttachedToWindow();
                if (standalone) {
                    animateProbe();
                    postDelayed(() -> finish(), 8500);
                }
            }

            @Override public boolean onTouchEvent(MotionEvent event) {
                switch (event.getActionMasked()) {
                    case MotionEvent.ACTION_DOWN:
                        marker = -1;
                        if (event.getX() < getWidth() * .3f && event.getY() < getHeight() * .3f) animateProbe();
                        break;
                    case MotionEvent.ACTION_MOVE:
                    case MotionEvent.ACTION_UP:
                        if (marker >= 0 || event.getActionMasked() == MotionEvent.ACTION_MOVE) {
                            marker = (int) (event.getX() * 256 / getWidth());
                            invalidate();
                        }
                        break;
                }
                return super.onTouchEvent(event);
            }

            // Encode the horizontal position above the click target. A skipped
            // intermediate frame must not shift subsequent timing samples.
            @Override protected void onDraw(Canvas canvas) {
                if (start != 0) {
                    long elapsed = SystemClock.uptimeMillis() - start;
                    if (elapsed < 8000) {
                        // Distinct frames even on a static desktop. Stay away
                        // from the click and drag markers.
                        float x = (++frame % 90) * getWidth() / 90f;
                        paint.setColor(Color.RED);
                        canvas.drawRect(x, getHeight() * .56f, x + getWidth() * .05f, getHeight() * .94f, paint);
                        postInvalidateOnAnimation();
                    } else {
                        Log.i("MetalCastProbe", "display=" + getDisplay().getDisplayId() + " Hz=" + getDisplay().getRefreshRate()
                                + " draw_fps=" + (frame * 1000f / elapsed));
                        start = 0;
                    }
                }
                if (marker < 0) return;
                float step = getWidth() / 8f;
                for (int i = 0; i < 8; i++) {
                    paint.setColor((marker & (1 << i)) == 0 ? Color.BLACK : Color.WHITE);
                    canvas.drawRect(i * step, getHeight() * .15f, (i + 1) * step, getHeight() * .38f, paint);
                }
            }
        };
        pad.setBackgroundColor(Color.BLACK);
        pad.setOnClickListener(v -> {
            v.setSelected(!v.isSelected());
            v.setBackgroundColor(v.isSelected() ? Color.WHITE : Color.BLACK);
        });
        setContentView(pad);
    }
}
