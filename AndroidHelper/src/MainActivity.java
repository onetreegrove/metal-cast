package com.justonetree.metalcast.helper;

import android.app.Activity;
import android.app.AlertDialog;
import android.app.admin.DevicePolicyManager;
import android.content.ComponentName;
import android.content.Intent;
import android.content.pm.PackageManager;
import android.graphics.Color;
import android.os.Build;
import android.os.Bundle;
import android.os.UserManager;
import android.view.View;
import android.widget.Button;
import android.widget.LinearLayout;
import android.widget.ScrollView;
import android.widget.TextView;

public final class MainActivity extends Activity {
    private static final int CREATE_WORK = 1;
    private TextView status;
    private Button setup;

    private TextView text(LinearLayout parent, String value, int size, int color) {
        TextView label = new TextView(this);
        label.setText(value);
        label.setTextSize(size);
        label.setTextColor(color);
        label.setLineSpacing(0, 1.18f);
        label.setPadding(0, 16, 0, 16);
        parent.addView(label);
        return label;
    }

    @Override protected void onCreate(Bundle state) {
        super.onCreate(state);
        ScrollView root = new ScrollView(this);
        LinearLayout body = new LinearLayout(this);
        body.setOrientation(LinearLayout.VERTICAL);
        int margin = (int)(24 * getResources().getDisplayMetrics().density);
        body.setPadding(margin, margin * 3, margin, margin * 2);
        root.addView(body);
        text(body, "MetalCast Helper 1.2", 16, Color.rgb(28, 102, 210));
        text(body, "应用分身", 28, Color.BLACK);
        status = text(body, "", 18, Color.rgb(20, 90, 165));
        setup = new Button(this);
        setup.setOnClickListener(v -> beginSetup());
        text(body, "确认后，MetalCast Helper 将成为新工作资料的管理员。分身与个人应用分别保存数据，需要单独登录。", 16, Color.DKGRAY);
        text(body, "辅助程序不联网。请只授权可信的电脑。移除工作资料会删除其中所有应用和数据。", 16, Color.DKGRAY);
        body.addView(setup);
        setContentView(root);
        showState();
    }

    private boolean allowed() {
        DevicePolicyManager policy = getSystemService(DevicePolicyManager.class);
        return policy != null && !getSystemService(UserManager.class).isManagedProfile()
                && getPackageManager().hasSystemFeature(PackageManager.FEATURE_DEVICE_ADMIN)
                && getPackageManager().hasSystemFeature(PackageManager.FEATURE_MANAGED_USERS)
                && policy.isProvisioningAllowed(DevicePolicyManager.ACTION_PROVISION_MANAGED_PROFILE);
    }

    private boolean needsRedroidConsent() {
        if (!"redroid".equalsIgnoreCase(Build.BRAND)) return false;
        UserManager users = getSystemService(UserManager.class);
        DevicePolicyManager policy = getSystemService(DevicePolicyManager.class);
        return policy != null && RedroidSetup.eligible(Build.BRAND, Build.PRODUCT, Build.MODEL,
                users.isSystemUser(), users.getUserProfiles().size(), policy.getStorageEncryptionStatus());
    }

    private void showState() {
        setup.setVisibility(View.GONE);
        DevicePolicyManager policy = getSystemService(DevicePolicyManager.class);
        if (getSystemService(UserManager.class).isManagedProfile()) {
            status.setText(policy != null && policy.isProfileOwnerApp(getPackageName())
                    ? "工作资料已启用，请回到 Mac 刷新应用列表。" : "请在个人空间打开辅助程序。");
        } else if (!getPackageManager().hasSystemFeature(PackageManager.FEATURE_MANAGED_USERS)
                || !getPackageManager().hasSystemFeature(PackageManager.FEATURE_DEVICE_ADMIN)) {
            status.setText("当前设备缺少工作资料或设备管理功能，无法创建分身。");
        } else if (allowed()) {
            boolean redroid = needsRedroidConsent();
            status.setText(redroid
                    ? "此 ReDroid 不支持 Android 存储加密。请先了解未加密存储的风险，再决定是否创建工作资料。"
                    : "可以创建工作资料。完成后请回到 Mac 继续创建分身。");
            setup.setText(redroid ? "查看未加密设置" : "继续到系统设置");
            setup.setVisibility(View.VISIBLE);
        } else if (getSystemService(UserManager.class).getUserProfiles().size() > 1) {
            status.setText("已检测到其他用户空间，请回到 Mac 刷新并检查工作资料状态。");
        } else {
            status.setText("无法新增工作资料。若已创建，请回到 Mac 刷新。请保留已有的单位工作资料。");
        }
    }

    private void beginSetup() {
        if (!allowed()) { showState(); return; }
        if (!needsRedroidConsent()) {
            provision(false);
            return;
        }
        new AlertDialog.Builder(this)
                .setTitle("在未加密的 ReDroid 上继续？")
                .setMessage("本次设置将请求 Android 跳过存储加密要求。分身仍与个人应用分开保存数据，但能读取宿主机数据卷的人可能看到其中的内容。仅建议在可信的测试环境中使用。")
                .setNegativeButton("取消", null)
                .setPositiveButton("接受风险并继续", (dialog, which) -> provision(true))
                .show();
    }

    private void provision(boolean consent) {
        // Consent applies only to this click. Never trust extras from the exported launcher.
        if (!allowed() || consent != needsRedroidConsent()) { showState(); return; }
        Intent intent = new Intent(DevicePolicyManager.ACTION_PROVISION_MANAGED_PROFILE)
                .putExtra(DevicePolicyManager.EXTRA_PROVISIONING_DEVICE_ADMIN_COMPONENT_NAME,
                        new ComponentName(this, ProfileAdmin.class));
        if (consent) {
            intent.putExtra(DevicePolicyManager.EXTRA_PROVISIONING_SKIP_ENCRYPTION, true);
        }
        try {
            startActivityForResult(intent, CREATE_WORK);
        } catch (android.content.ActivityNotFoundException | SecurityException error) {
            status.setText("系统未允许创建工作资料，请检查手机设置。");
        }
    }

    @Override protected void onActivityResult(int request, int result, Intent data) {
        super.onActivityResult(request, result, data);
        if (request != CREATE_WORK) return;
        showState();
        if (result == RESULT_OK) {
            setup.setVisibility(View.GONE);
            status.setText("请等系统完成工作资料设置，然后在 Mac 上刷新。");
        } else {
            status.setText("设置已取消或未完成，可在检查系统限制后重试。");
        }
    }
}
