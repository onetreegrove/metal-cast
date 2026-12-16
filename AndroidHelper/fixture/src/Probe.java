package com.justonetree.metalcast.probe;

import android.app.Activity;
import android.content.SharedPreferences;
import android.os.Bundle;
import android.view.Gravity;
import android.widget.TextView;
import android.widget.LinearLayout;
import android.widget.EditText;
import android.content.Intent;
import android.widget.Button;

// Offline fixture for checking per-user data, input routing and process restarts.
public final class Probe extends Activity {
    @Override protected void onCreate(Bundle state) {
        super.onCreate(state);
        SharedPreferences prefs = getSharedPreferences("probe", MODE_PRIVATE);
        TextView text = new TextView(this);
        text.setGravity(Gravity.CENTER);
        text.setTextSize(28);
        Runnable render = () -> {
            String value = android.os.Process.myUserHandle() + " count=" + prefs.getInt("count", 0);
            text.setText(value);
            android.util.Log.i("CloneProbe", value);
        };
        text.setOnClickListener(v -> {
            prefs.edit().putInt("count", prefs.getInt("count", 0) + 1).apply();
            render.run();
        });
        LinearLayout body = new LinearLayout(this);
        body.setOrientation(LinearLayout.VERTICAL);
        body.addView(text, new LinearLayout.LayoutParams(-1, 0, 3f));
        Button signIn = new Button(this);
        signIn.setText("Offline login");
        signIn.setOnClickListener(v -> startActivity(new Intent(this, Login.class)));
        body.addView(signIn, new LinearLayout.LayoutParams(-1, 0, 1f));
        setContentView(body);
        render.run();
        if (android.os.Build.VERSION.SDK_INT >= 33
                && getSystemService(android.os.UserManager.class).isManagedProfile()
                && !prefs.getBoolean("asked", false)) {
            prefs.edit().putBoolean("asked", true).apply();
            requestPermissions(new String[] {android.Manifest.permission.POST_NOTIFICATIONS}, 12);
        }
    }

    // A separate activity exercises a realistic login transition without a
    // network connection, credentials or any access to real accounts.
    public static final class Login extends Activity {
        @Override protected void onCreate(Bundle state) {
            super.onCreate(state);
            EditText editor = new EditText(this);
            editor.setSingleLine();
            editor.setShowSoftInputOnFocus(false);
            editor.setOnEditorActionListener((v, action, event) -> {
                String value = v.getText().toString();
                String marker = "分身测试".equals(value) ? "work" : "个人测试".equals(value) ? "personal" : "other";
                android.util.Log.i("CloneProbe", android.os.Process.myUserHandle() + " input=" + marker);
                finish();
                return true;
            });
            setContentView(editor);
            editor.requestFocus();
        }
    }
}
