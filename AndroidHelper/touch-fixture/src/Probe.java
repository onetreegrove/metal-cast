package com.justonetree.metalcast.touchprobe;

import android.app.Activity;
import android.graphics.Color;
import android.os.Bundle;
import android.view.View;

// The center pixel changes only on a completed click, never on hover or a new keyframe.
public final class Probe extends Activity {
    @Override protected void onCreate(Bundle state) {
        super.onCreate(state);
        View pad = new View(this);
        pad.setBackgroundColor(Color.BLACK);
        pad.setOnClickListener(v -> {
            v.setSelected(!v.isSelected());
            v.setBackgroundColor(v.isSelected() ? Color.WHITE : Color.BLACK);
        });
        setContentView(pad);
    }
}
