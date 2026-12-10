package com.defold.iap;

public interface IListProductsListener {
	// Raw Google Play diagnostics are only valid when hasBillingResult is true.
	public void onProductsResult(int resultCode, String productList, long cmdHandle, boolean hasBillingResult, int billingCode, String billingMessage);
}
