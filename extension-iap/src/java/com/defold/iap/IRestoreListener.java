package com.defold.iap;

public interface IRestoreListener extends IPurchaseListener {
    void onRestoreResult(int responseCode, int transactionCount, long requestId, boolean hasBillingResult, int billingCode, String billingMessage);
}
