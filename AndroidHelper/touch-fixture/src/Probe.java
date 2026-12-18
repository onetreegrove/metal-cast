package com.justonetree.metalcast.touchprobe;

import android.app.Activity;
import android.graphics.Canvas;
import android.graphics.Color;
import android.graphics.Paint;
import android.os.Bundle;
import android.view.MotionEvent;
import android.view.View;

// The center pixel changes only on a completed click, never on hover or a new keyframe.
public final class Probe extends Activity {
    @Override protected void onCreate(Bundle state) {
        super.onCreate(state);
        View pad = new View(this) {
            private final Paint paint = new Paint();
            private int marker = -1;

            @Override public boolean onTouchEvent(MotionEvent event) {
                switch (event.getActionMasked()) {
                    case MotionEvent.ACTION_DOWN:
                        marker = -1;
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
