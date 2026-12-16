package com.justonetree.metalcast.helper;

import android.app.admin.DevicePolicyManager;

final class RedroidSetup {
    private RedroidSetup() {}

    static boolean eligible(String brand, String product, String model,
                            boolean systemUser, int profileCount, int encryptionStatus) {
        return "redroid".equalsIgnoreCase(brand)
                && product != null && product.startsWith("redroid_")
                && model != null && model.startsWith("redroid")
                && systemUser && profileCount == 1
                && encryptionStatus == DevicePolicyManager.ENCRYPTION_STATUS_UNSUPPORTED;
    }
}
