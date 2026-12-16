package com.justonetree.metalcast.helper;

import static android.app.admin.DevicePolicyManager.*;
import static com.justonetree.metalcast.helper.RedroidSetup.eligible;

public final class RedroidSetupTest {
    public static void main(String[] args) {
        String brand = "redroid", product = "redroid_x86_64", model = "redroid14_x86_64";
        int unsupported = ENCRYPTION_STATUS_UNSUPPORTED;
        assert eligible(brand, product, model, true, 1, unsupported);
        assert !eligible("OPPO", product, model, true, 1, unsupported);
        assert !eligible(brand, "phone", model, true, 1, unsupported);
        assert !eligible(brand, product, "phone", true, 1, unsupported);
        assert !eligible(brand, product, model, false, 1, unsupported);
        assert !eligible(brand, product, model, true, 2, unsupported);
        for (int status : new int[]{ENCRYPTION_STATUS_INACTIVE, ENCRYPTION_STATUS_ACTIVATING,
                ENCRYPTION_STATUS_ACTIVE, ENCRYPTION_STATUS_ACTIVE_PER_USER, -1}) {
            assert !eligible(brand, product, model, true, 1, status);
        }
    }
}
