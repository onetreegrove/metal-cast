package com.justonetree.metalcast;

import android.content.Context;
import android.graphics.Bitmap;
import android.graphics.Canvas;
import android.graphics.drawable.Drawable;
import android.os.Looper;
import android.util.Base64;
import java.io.ByteArrayOutputStream;

// Short-lived app_process entry point. Only rasterize icons, never load application code.
public final class DesktopIcons {
    public static void main(String[] args) throws Exception {
        if (args.length < 2 || args.length > 33) return;
        Looper.prepareMainLooper();
        Class<?> thread = Class.forName("android.app.ActivityThread");
        Object main = thread.getMethod("systemMain").invoke(null);
        Context system = (Context) thread.getMethod("getSystemContext").invoke(main);
        int user = Integer.parseInt(args[0]);
        if (user < 0) return;
        if (user != 0) {
            Class<?> handle = Class.forName("android.os.UserHandle");
            Object target = handle.getMethod("of", int.class).invoke(null, user);
            system = (Context) Context.class.getMethod("createContextAsUser", handle, int.class)
                    .invoke(system, target, 0);
        }
        for (int i = 1; i < args.length; i++) {
            try {
                Drawable icon = system.getPackageManager().getApplicationIcon(args[i]);
                Bitmap image = Bitmap.createBitmap(96, 96, Bitmap.Config.ARGB_8888);
                icon.setBounds(0, 0, 96, 96);
                icon.draw(new Canvas(image));
                ByteArrayOutputStream png = new ByteArrayOutputStream();
                image.compress(Bitmap.CompressFormat.PNG, 100, png);
                image.recycle();
                System.out.println(args[i] + " " + Base64.encodeToString(png.toByteArray(), Base64.NO_WRAP));
            } catch (Exception ignored) {
                // A disappearing package or broken drawable should not drop the batch.
            }
        }
    }
}
