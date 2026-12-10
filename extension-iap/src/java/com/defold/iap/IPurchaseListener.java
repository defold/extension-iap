package com.defold.iap;

public interface IPurchaseListener {
	// Raw Google Play diagnostics are only valid when hasBillingResult is true.
	public void onPurchaseResult(int responseCode, String purchaseData, boolean hasBillingResult, int billingCode, String billingMessage);
}
