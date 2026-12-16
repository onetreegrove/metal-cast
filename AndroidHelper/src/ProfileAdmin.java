package com.justonetree.metalcast.helper;

import android.app.admin.DeviceAdminReceiver;
import android.app.admin.DevicePolicyManager;
import android.content.ComponentName;
import android.content.Context;
import android.content.Intent;
import android.os.UserManager;

public final class ProfileAdmin extends DeviceAdminReceiver {
    static boolean enable(Context context) {
        DevicePolicyManager manager = context.getSystemService(DevicePolicyManager.class);
        if (!context.getSystemService(UserManager.class).isManagedProfile()
                || !manager.isProfileOwnerApp(context.getPackageName())) return false;
        ComponentName admin = new ComponentName(context, ProfileAdmin.class);
        manager.setProfileName(admin, "MetalCast");
        manager.setProfileEnabled(admin);
        return true;
    }

    @Override public void onProfileProvisioningComplete(Context context, Intent intent) {
        enable(context);
    }
}
