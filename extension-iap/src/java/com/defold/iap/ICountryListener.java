package com.defold.iap;

public interface ICountryListener {
    void onCountryResult(int responseCode, String country, long requestId, boolean hasBillingResult, int billingCode, String billingMessage);
}
