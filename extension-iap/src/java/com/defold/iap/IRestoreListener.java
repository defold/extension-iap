package com.defold.iap;

public interface IRestoreListener extends IPurchaseListener {
    default void onPurchaseResult(int responseCode, String purchaseData, long requestId, boolean hasBillingResult, int billingCode, String billingMessage) {
        onPurchaseResult(responseCode, purchaseData, hasBillingResult, billingCode, billingMessage);
    }

    void onRestoreResult(int responseCode, int transactionCount, long requestId, boolean hasBillingResult, int billingCode, String billingMessage);
}
