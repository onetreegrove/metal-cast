package com.justonetree.metalcast.helper;

import android.app.Activity;
import android.app.admin.DevicePolicyManager;
import android.content.Intent;
import android.os.Bundle;
import java.util.ArrayList;

// Only the system provisioning flow can enter here. Never accept device ownership.
public final class ProvisioningActivity extends Activity {
    @Override protected void onCreate(Bundle state) {
        super.onCreate(state);
        Intent intent = getIntent();
        if (DevicePolicyManager.ACTION_GET_PROVISIONING_MODE.equals(intent.getAction())) {
            ArrayList<Integer> modes = intent.getIntegerArrayListExtra(
                    DevicePolicyManager.EXTRA_PROVISIONING_ALLOWED_PROVISIONING_MODES);
            int work = DevicePolicyManager.PROVISIONING_MODE_MANAGED_PROFILE;
            if (modes != null && modes.contains(work)) {
                setResult(RESULT_OK, new Intent().putExtra(DevicePolicyManager.EXTRA_PROVISIONING_MODE, work));
            }
        } else if (DevicePolicyManager.ACTION_ADMIN_POLICY_COMPLIANCE.equals(intent.getAction())
                && ProfileAdmin.enable(this)) {
            setResult(RESULT_OK);
        }
        finish();
    }
}
