package com.defold.iap;

import java.text.SimpleDateFormat;
import java.util.ArrayList;
import java.util.Date;
import java.util.Iterator;
import java.util.List;
import java.util.Map;
import java.util.HashMap;
import java.util.Set;
import java.util.HashSet;
import java.util.concurrent.ArrayBlockingQueue;
import java.util.concurrent.BlockingQueue;

import org.json.JSONException;
import org.json.JSONObject;
import org.json.JSONArray;

import android.app.Activity;
import android.util.Log;

import com.android.billingclient.api.BillingClient;
import com.android.billingclient.api.BillingClient.BillingResponseCode;
import com.android.billingclient.api.BillingClient.ProductType;
import com.android.billingclient.api.BillingResult;
import com.android.billingclient.api.BillingConfig;
import com.android.billingclient.api.BillingConfigResponseListener;
import com.android.billingclient.api.GetBillingConfigParams;
import com.android.billingclient.api.PendingPurchasesParams;
import com.android.billingclient.api.Purchase;
import com.android.billingclient.api.Purchase.PurchaseState;
import com.android.billingclient.api.ProductDetails;
import com.android.billingclient.api.UnfetchedProduct;
import com.android.billingclient.api.ProductDetails.OneTimePurchaseOfferDetails;
import com.android.billingclient.api.ProductDetails.PricingPhases;
import com.android.billingclient.api.ProductDetails.PricingPhase;
import com.android.billingclient.api.ProductDetails.RecurrenceMode;
import com.android.billingclient.api.ProductDetails.SubscriptionOfferDetails;
import com.android.billingclient.api.ConsumeParams;
import com.android.billingclient.api.BillingFlowParams;
import com.android.billingclient.api.BillingFlowParams.ProductDetailsParams;
import com.android.billingclient.api.QueryPurchasesParams;
import com.android.billingclient.api.QueryProductDetailsParams;
import com.android.billingclient.api.QueryProductDetailsParams.Product;
import com.android.billingclient.api.QueryProductDetailsResult;
import com.android.billingclient.api.AcknowledgePurchaseParams;
import com.android.billingclient.api.PurchasesUpdatedListener;
import com.android.billingclient.api.BillingClientStateListener;
import com.android.billingclient.api.ConsumeResponseListener;
import com.android.billingclient.api.PurchasesResponseListener;
import com.android.billingclient.api.ProductDetailsResponseListener;
import com.android.billingclient.api.AcknowledgePurchaseResponseListener;

public class IapGooglePlay implements PurchasesUpdatedListener {
    public static final String TAG = "IapGooglePlay";

    private Map<String, ProductDetails> products = new HashMap<String, ProductDetails>();
    private BillingClient billingClient;
    private IPurchaseListener purchaseListener;
    private boolean autoFinishTransactions;
    private Activity activity;

    public IapGooglePlay(Activity activity, boolean autoFinishTransactions) {
        this.activity = activity;
        this.autoFinishTransactions = autoFinishTransactions;

        PendingPurchasesParams pendingPurchasesParams = PendingPurchasesParams.newBuilder().enableOneTimeProducts().build();
        billingClient = BillingClient.newBuilder(activity)
            .setListener(this)
            .enablePendingPurchases(pendingPurchasesParams)
            .enableAutoServiceReconnection()
            .build();
        billingClient.startConnection(new BillingClientStateListener() {
            @Override
            public void onBillingSetupFinished(BillingResult billingResult) {
                if (billingResult.getResponseCode() == BillingResponseCode.OK) {
                    Log.v(TAG, "Setup finished");
                    // NOTE: we will not query purchases here. This is done
                    // when the extension listener is set
                }
                else {
                    Log.wtf(TAG, "Setup error: " + billingResult.getDebugMessage());
                }
            }

            @Override
            public void onBillingServiceDisconnected() {
                Log.v(TAG, "Service disconnected");
            }
        });
    }

    public void stop() {
        Log.d(TAG, "stop()");
        billingClient.endConnection();
    }

    public void getCountry(final ICountryListener listener, final long requestId) {
        GetBillingConfigParams params = GetBillingConfigParams.newBuilder().build();
        billingClient.getBillingConfigAsync(params, new BillingConfigResponseListener() {
            @Override
            public void onBillingConfigResponse(BillingResult result, BillingConfig config) {
                String country = null;
                if (result.getResponseCode() == BillingResponseCode.OK && config != null) {
                    country = config.getCountryCode();
                }
                listener.onCountryResult(billingResultToDefoldResponse(result), country, requestId,
                    true, result.getResponseCode(), result.getDebugMessage());
            }
        });
    }

    private String toISO8601(final Date date) {
        String formatted = new SimpleDateFormat("yyyy-MM-dd'T'HH:mm:ssZ").format(date);
        return formatted.substring(0, 22) + ":" + formatted.substring(22);
    }

    private String convertPurchase(Purchase purchase) {
        // original JSON:
        // {
        // 	"orderId":"GPA.3301-1670-7033-37542",
        // 	"packageName":"com.defold.extension.iap",
        // 	"productId":"com.defold.iap.goldbar.medium",
        // 	"purchaseTime":1595455967875,
        // 	"purchaseState":0,
        // 	"purchaseToken":"kacckamkehbbammphdcnhbme.AO-J1OxznnK6E8ILqaAgrPa-3sfaHny424R1e_ZJ2LkaJVsy-5aEOmHizw0vUp-017m8OUvw1rSvfAHbOog1fIvDGJmjaze3MEVFOh1ayJsNFfPDUGwMA_u_9rlV7OqX_nnIyDShH2KE5WrnMC0yQyw7sg5hfgeW6A",
        // 	"acknowledged":false
        // }
        Log.d(TAG, "convertPurchase() original json: " + purchase.getOriginalJson());
        JSONObject p = new JSONObject();
        try {
            JSONObject original = new JSONObject(purchase.getOriginalJson());
            p.put("ident", original.get("productId"));
            p.put("state", purchaseStateToDefoldState(purchase.getPurchaseState()));
            p.put("trans_ident", purchase.getOrderId());
            p.put("date", toISO8601(new Date(purchase.getPurchaseTime())));
            p.put("receipt", purchase.getPurchaseToken());
            p.put("signature", purchase.getSignature());
            p.put("original_json", purchase.getOriginalJson());
        }
        catch (JSONException e) {
            Log.wtf(TAG, "Failed to convert purchase", e);
        }
        return p.toString();
    }

    private JSONArray convertSubscriptionOfferPricingPhases(SubscriptionOfferDetails details) {
        JSONArray a = new JSONArray();
        try {
            List<PricingPhase> pricingPhases = details.getPricingPhases().getPricingPhaseList();
            for (PricingPhase pricingPhase : pricingPhases) {
                JSONObject o = new JSONObject();
                o.put("price_string", pricingPhase.getFormattedPrice());
                o.put("price", pricingPhase.getPriceAmountMicros() * 0.000001);
                o.put("currency_code", pricingPhase.getPriceCurrencyCode());
                o.put("billing_period", pricingPhase.getBillingPeriod());
                o.put("billing_cycle_count", pricingPhase.getBillingCycleCount());
                switch (pricingPhase.getRecurrenceMode()) {
                case RecurrenceMode.FINITE_RECURRING:
                    o.put("recurrence_mode", "FINITE");
                    break;
                case RecurrenceMode.INFINITE_RECURRING:
                    o.put("recurrence_mode", "INFINITE");
                    break;
                default:
                case RecurrenceMode.NON_RECURRING:
                    o.put("recurrence_mode", "NONE");
                    break;
                }
                a.put(o);
            }
        }
        catch(JSONException e) {
            Log.wtf(TAG, "Failed to convert subscription offer pricing phases", e);
        }
        return a;
    }

    private void addOneTimeOfferDetailsToJSON(OneTimePurchaseOfferDetails offerDetails, JSONObject p) throws JSONException {
        p.put("price_string", offerDetails.getFormattedPrice());
        p.put("currency_code", offerDetails.getPriceCurrencyCode());
        p.put("price", offerDetails.getPriceAmountMicros() * 0.000001);
        p.put("token", offerDetails.getOfferToken());
    }
    private JSONObject oneTimeOfferDetailsToJSON(OneTimePurchaseOfferDetails offerDetails) throws JSONException {
        JSONObject p = new JSONObject();
        addOneTimeOfferDetailsToJSON(offerDetails, p);
        return p;
    }

    private void addSubscriptionOfferDetailsToJSON(SubscriptionOfferDetails offerDetails, JSONObject p) throws JSONException {
        p.put("token", offerDetails.getOfferToken());
        p.put("pricing", convertSubscriptionOfferPricingPhases(offerDetails));
    }
    private JSONObject subscriptionOfferDetailsToJSON(SubscriptionOfferDetails offerDetails) throws JSONException {
        JSONObject p = new JSONObject();
        addSubscriptionOfferDetailsToJSON(offerDetails, p);
        return p;
    }

    private JSONObject convertProductDetails(ProductDetails productDetails) {
        JSONObject p = new JSONObject();
        try {
            p.put("ident", productDetails.getProductId());
            p.put("title", productDetails.getTitle());
            p.put("description", productDetails.getDescription());
            if (productDetails.getProductType().equals(ProductType.INAPP)) {
                List<OneTimePurchaseOfferDetails> offerDetailsList = productDetails.getOneTimePurchaseOfferDetailsList();
                if (offerDetailsList != null && !offerDetailsList.isEmpty()) {
                    addOneTimeOfferDetailsToJSON(offerDetailsList.get(0), p);
                    JSONArray a = new JSONArray();
                    for (OneTimePurchaseOfferDetails offerDetails : offerDetailsList)
                    {
                        a.put(oneTimeOfferDetailsToJSON(offerDetails));
                    }
                    p.put("onetime", a);
                }
                else {
                    Log.w(TAG, "No one-time purchase offers returned for product " + productDetails.getProductId());
                }
            }
            else if (productDetails.getProductType().equals(ProductType.SUBS)) {
                List<SubscriptionOfferDetails> offerDetailsList = productDetails.getSubscriptionOfferDetails();
                if (offerDetailsList != null && !offerDetailsList.isEmpty())
                {
                    JSONArray a = new JSONArray();
                    for (SubscriptionOfferDetails offerDetails : offerDetailsList) {
                        a.put(subscriptionOfferDetailsToJSON(offerDetails));
                    }
                    p.put("subscriptions", a);
                }
                else {
                    Log.w(TAG, "No subscription offers returned for product " + productDetails.getProductId());
                }
            }
            else {
                Log.i(TAG, "convertProductDetails() unknown product type " + productDetails.getProductType());
            }
        }
        catch(JSONException e) {
            Log.wtf(TAG, "Failed to convert product details", e);
        }
        return p;
    }

    private int purchaseStateToDefoldState(int purchaseState) {
        int defoldState;
        switch(purchaseState) {
            case PurchaseState.PENDING:
                defoldState = IapJNI.TRANS_STATE_PURCHASING;
                break;
            case PurchaseState.PURCHASED:
                defoldState = IapJNI.TRANS_STATE_PURCHASED;
                break;
            default:
            case PurchaseState.UNSPECIFIED_STATE:
                defoldState = IapJNI.TRANS_STATE_UNVERIFIED;
                break;
        }
        return defoldState;
    }

    private int billingResponseCodeToDefoldResponse(int responseCode) {
        int defoldResponse;
        switch(responseCode) {
            case BillingResponseCode.BILLING_UNAVAILABLE:
                defoldResponse = IapJNI.BILLING_RESPONSE_RESULT_BILLING_UNAVAILABLE;
                break;
            case BillingResponseCode.DEVELOPER_ERROR:
                defoldResponse = IapJNI.BILLING_RESPONSE_RESULT_DEVELOPER_ERROR;
                break;
            case BillingResponseCode.ITEM_ALREADY_OWNED:
                defoldResponse = IapJNI.BILLING_RESPONSE_RESULT_ITEM_ALREADY_OWNED;
                break;
            case BillingResponseCode.ITEM_NOT_OWNED:
                defoldResponse = IapJNI.BILLING_RESPONSE_RESULT_ITEM_NOT_OWNED;
                break;
            case BillingResponseCode.ITEM_UNAVAILABLE:
                defoldResponse = IapJNI.BILLING_RESPONSE_RESULT_ITEM_UNAVAILABLE;
                break;
            case BillingResponseCode.OK:
                defoldResponse = IapJNI.BILLING_RESPONSE_RESULT_OK;
                break;
            case BillingResponseCode.SERVICE_UNAVAILABLE:
            case BillingResponseCode.SERVICE_DISCONNECTED:
                defoldResponse = IapJNI.BILLING_RESPONSE_RESULT_SERVICE_UNAVAILABLE;
                break;
            case BillingResponseCode.USER_CANCELED:
                defoldResponse = IapJNI.BILLING_RESPONSE_RESULT_USER_CANCELED;
                break;
            case BillingResponseCode.NETWORK_ERROR:  // new in Play Billing Library 6.0.0
                defoldResponse = IapJNI.BILLING_RESPONSE_RESULT_NETWORK_ERROR;
                break;
            case BillingResponseCode.FEATURE_NOT_SUPPORTED:
            case BillingResponseCode.ERROR:
            default:
                defoldResponse = IapJNI.BILLING_RESPONSE_RESULT_ERROR;
                break;
        }
        Log.d(TAG, "billingResponseCodeToDefoldResponse: " + responseCode + " defoldResponse: " + defoldResponse);
        return defoldResponse;
    }

    private int billingResultToDefoldResponse(BillingResult result) {
        return billingResponseCodeToDefoldResponse(result.getResponseCode());
    }

    private void invokeOnPurchaseResultListener(IPurchaseListener purchaseListener, int billingResultCode, String purchaseData) {
        invokeOnPurchaseResultListener(purchaseListener, billingResultCode, purchaseData, null);
    }
    private void invokeOnPurchaseResultListener(IPurchaseListener purchaseListener, int billingResultCode, String purchaseData, BillingResult billingResult) {
        if (purchaseListener == null) {
            Log.w(TAG, "Received billing result but no listener has been set");
            return;
        }
        purchaseListener.onPurchaseResult(billingResultCode, purchaseData, billingResult != null, billingResult != null ? billingResult.getResponseCode() : 0, billingResult != null ? billingResult.getDebugMessage() : null);
    }
    private void invokeOnPurchaseResultListener(IPurchaseListener purchaseListener, BillingResult billingResult, Purchase purchase) {
        invokeOnPurchaseResultListener(purchaseListener, billingResultToDefoldResponse(billingResult), convertPurchase(purchase), billingResult);
    }
    private void invokeOnPurchaseResultListener(IPurchaseListener purchaseListener, BillingResult billingResult) {
        invokeOnPurchaseResultListener(purchaseListener, billingResultToDefoldResponse(billingResult), "", billingResult);
    }

    /**
     * This method is called either explicitly from Lua or from extension code
     * when "set_listener()" is called from Lua.
     * The method will query purchases and try to handle them one by one (either
     * trying to consume/finish them or simply notify the provided listener).
     */
    public void processPendingConsumables(final IPurchaseListener purchaseListener) {
        Log.d(TAG, "processPendingConsumables()");
        queryPurchases(purchaseListener, null, 0);
    }

    private void queryPurchases(final IPurchaseListener purchaseListener, final IRestoreListener restoreListener, final long requestId) {
        class PurchaseQuery implements PurchasesResponseListener, ConsumeResponseListener {
            private final List<Purchase> allPurchases = new ArrayList<Purchase>();
            private int queries = 2;
            private int pendingConsumes;
            private BillingResult result;

            private void recordResult(BillingResult billingResult) {
                // Retain the first failure if other queries or consumes succeed.
                if (result == null || result.getResponseCode() == BillingResponseCode.OK) {
                    result = billingResult;
                }
            }

            private void complete() {
                if (restoreListener != null) {
                    // The engine compares this count with the transactions delivered to Lua for this request.
                    restoreListener.onRestoreResult(billingResultToDefoldResponse(result), allPurchases.size(), requestId,
                        true, result.getResponseCode(), result.getDebugMessage());
                }
            }

            @Override
            public void onQueryPurchasesResponse(BillingResult billingResult, List<Purchase> purchases) {
                synchronized (this) {
                    recordResult(billingResult);
                    if (billingResult.getResponseCode() != BillingResponseCode.OK) {
                        Log.e(TAG, "Unable to query pending purchases: " + billingResult.getDebugMessage());
                    } else if (purchases != null) {
                        allPurchases.addAll(purchases);
                    }
                    if (--queries != 0) {
                        return;
                    }
                    pendingConsumes = allPurchases.size();
                }

                for (Purchase purchase : allPurchases) {
                    handlePurchase(purchase, purchaseListener, restoreListener == null ? null : this);
                }
                if (!autoFinishTransactions || allPurchases.isEmpty()) {
                    complete();
                }
            }

            @Override
            public synchronized void onConsumeResponse(BillingResult billingResult, String purchaseToken) {
                recordResult(billingResult);
                if (--pendingConsumes == 0) {
                    complete();
                }
            }
        }

        PurchaseQuery purchasesListener = new PurchaseQuery();
        final QueryPurchasesParams inappParams = QueryPurchasesParams.newBuilder().setProductType(ProductType.INAPP).build();
        final QueryPurchasesParams subsParams = QueryPurchasesParams.newBuilder().setProductType(ProductType.SUBS).build();
        billingClient.queryPurchasesAsync(inappParams, purchasesListener);
        billingClient.queryPurchasesAsync(subsParams, purchasesListener);
    }

    /**
     * Consume a purchase. This will acknowledge the purchase and make it
     * available to buy again.
     */
    private void consumePurchase(final String purchaseToken, final ConsumeResponseListener consumeListener) {
        Log.d(TAG, "consumePurchase() " + purchaseToken);
        final ConsumeParams consumeParams = ConsumeParams.newBuilder()
            .setPurchaseToken(purchaseToken)
            .build();

        billingClient.consumeAsync(consumeParams, consumeListener);
    }

    /**
     * Called from Lua. This method will try to consume a purchase.
     */
    public void finishTransaction(final String purchaseToken, final IPurchaseListener purchaseListener) {
        Log.d(TAG, "finishTransaction() " + purchaseToken);
        consumePurchase(purchaseToken, new ConsumeResponseListener() {
            @Override
            public void onConsumeResponse(BillingResult billingResult, String purchaseToken) {
                Log.d(TAG, "finishTransaction() response code " + billingResult.getResponseCode() + " purchaseToken: " + purchaseToken);
                // note: we only call the purchase listener if an error happens
                if (billingResult.getResponseCode() != BillingResponseCode.OK) {
                    Log.e(TAG, "Unable to consume purchase: " + billingResult.getDebugMessage());
                    invokeOnPurchaseResultListener(purchaseListener, billingResult);
                }
            }
        });
    }

    /**
     * Called from Lua. This method will try to acknowledge a purchase (but not finish/consume it).
     */
    public void acknowledgeTransaction(final String purchaseToken, final IPurchaseListener purchaseListener) {
        Log.d(TAG, "acknowledgeTransaction() " + purchaseToken);

        AcknowledgePurchaseParams acknowledgeParams = AcknowledgePurchaseParams.newBuilder()
            .setPurchaseToken(purchaseToken)
            .build();

        billingClient.acknowledgePurchase(acknowledgeParams, new AcknowledgePurchaseResponseListener() {
            @Override
            public void onAcknowledgePurchaseResponse(BillingResult billingResult) {
                Log.d(TAG, "acknowledgeTransaction() response code " + billingResult.getResponseCode());
                // note: we only call the purchase listener if an error happens
                if (billingResult.getResponseCode() != BillingResponseCode.OK) {
                    Log.e(TAG, "Unable to acknowledge purchase: " + billingResult.getDebugMessage());
                    invokeOnPurchaseResultListener(purchaseListener, billingResult);
                }
            }
        });
    }

    /**
     * Handle a purchase. If the extension is configured to automatically
     * finish transactions the purchase will be immediately consumed. Otherwise
     * the product will be returned via the listener without being consumed.
     * NOTE: Billing 3.0+ requires purchases to be acknowledged within 3 days of
     * purchase unless they are consumed.
     */
    private void handlePurchase(final Purchase purchase, final IPurchaseListener purchaseListener, final ConsumeResponseListener afterConsume) {
        if (this.autoFinishTransactions) {
            consumePurchase(purchase.getPurchaseToken(), new ConsumeResponseListener() {
                @Override
                public void onConsumeResponse(BillingResult billingResult, String purchaseToken) {
                    Log.d(TAG, "handlePurchase() response code " + billingResult.getResponseCode() + " purchaseToken: " + purchaseToken);
                    invokeOnPurchaseResultListener(purchaseListener, billingResult, purchase);
                    if (afterConsume != null) {
                        afterConsume.onConsumeResponse(billingResult, purchaseToken);
                    }
                }
            });
        }
        else {
            invokeOnPurchaseResultListener(purchaseListener, billingResponseCodeToDefoldResponse(BillingResponseCode.OK), convertPurchase(purchase));
        }
    }

    /**
     * BillingClient listener set in the constructor.
     */
    @Override
    public void onPurchasesUpdated(BillingResult billingResult, List<Purchase> purchases) {
        if (billingResult.getResponseCode() == BillingResponseCode.OK) {
            if (purchases != null && !purchases.isEmpty()) {
                for (Purchase purchase : purchases) {
                    if (purchase != null) {
                        handlePurchase(purchase, this.purchaseListener, null);
                    }
                }
            }
        }
        else {
            invokeOnPurchaseResultListener(this.purchaseListener, billingResult);
        }
    }

    /**
     * Buy a product. This method stores the listener and uses it in the
     * onPurchasesUpdated() callback.
     */
    private void buyProduct(ProductDetails pd, final String token, final IPurchaseListener purchaseListener) {
        this.purchaseListener = purchaseListener;

        List<ProductDetailsParams> productDetailsParams = new ArrayList();
        if (pd.getProductType().equals(ProductType.SUBS)) {
            productDetailsParams.add(ProductDetailsParams.newBuilder().setProductDetails(pd).setOfferToken(token).build());
        }
        else {
            productDetailsParams.add(ProductDetailsParams.newBuilder().setProductDetails(pd).build());
        }

        final BillingFlowParams billingFlowParams = BillingFlowParams.newBuilder().setProductDetailsParamsList(productDetailsParams).build();

        BillingResult billingResult = billingClient.launchBillingFlow(this.activity, billingFlowParams);
        if (billingResult.getResponseCode() != BillingResponseCode.OK) {
            Log.e(TAG, "Purchase failed: " + billingResult.getDebugMessage());
            invokeOnPurchaseResultListener(purchaseListener, billingResult);
        }
    }

    /**
     * Called from Lua.
     */
    public void buy(final String product, final String token, final IPurchaseListener purchaseListener) {
        Log.d(TAG, "buy()");

        ProductDetails pd = this.products.get(product);
        if (pd != null) {
            buyProduct(pd, token, purchaseListener);
        }
        else {
            List<String> productList = new ArrayList<String>();
            productList.add(product);
            queryProductDetailsAsync(productList, new ProductDetailsResponseListener() {
                @Override
                public void onProductDetailsResponse(BillingResult billingResult, QueryProductDetailsResult productDetailsResult) {
                    List<ProductDetails> productDetailsList = productDetailsResult.getProductDetailsList();
                    if (billingResult.getResponseCode() == BillingResponseCode.OK) {
                        if ((productDetailsList != null) && !productDetailsList.isEmpty())
                        {
                            for (ProductDetails productDetails : productDetailsList) {
                                if (productDetails != null) {
                                    buyProduct(productDetails, token, purchaseListener);
                                    break;
                                }
                            }
                        }
                        else
                        {
                            // This is a local error, not a response returned by Google Play.
                            Log.e(TAG, "Unable to get product details before buying: Product details list was empty");
                            invokeOnPurchaseResultListener(purchaseListener, IapJNI.BILLING_RESPONSE_RESULT_BILLING_UNAVAILABLE, "");
                        }
                    }
                    else {
                        Log.e(TAG, "Unable to get product details before buying: " + billingResult.getDebugMessage());
                        invokeOnPurchaseResultListener(purchaseListener, billingResult);
                    }
                }
            });
        }
    }

    // When both lookups fail, report a retryable failure if a retry could recover a product.
    // ITEM_UNAVAILABLE is the expected miss when querying a product under the other type.
    private static int productLookupErrorPriority(BillingResult result) {
        switch (result.getResponseCode()) {
            case BillingResponseCode.OK:
                return 0;
            case BillingResponseCode.ITEM_UNAVAILABLE:
                return 1;
            case BillingResponseCode.NETWORK_ERROR:
            case BillingResponseCode.SERVICE_DISCONNECTED:
            case BillingResponseCode.SERVICE_UNAVAILABLE:
            case BillingResponseCode.ERROR:
                return 3;
            default:
                return 2;
        }
    }

    /**
     * Get details for a list of products. The products can be a mix of
     * in-app products and subscriptions.
     */
    private void queryProductDetailsAsync(final List<String> productList, final ProductDetailsResponseListener listener) {
        class ProductDetailsQueries {
            private List<ProductDetails> allProductDetails = new ArrayList<ProductDetails>();
            private List<UnfetchedProduct> allUnfetchedProducts = new ArrayList<UnfetchedProduct>();
            private Set<String> unresolvedProductIds = new HashSet<String>(productList);
            private BillingResult inappResult;
            private BillingResult subsResult;
            private BillingResult firstSuccess;

            ProductDetailsResponseListener listenerFor(final String productType) {
                return new ProductDetailsResponseListener() {
                    @Override
                    public void onProductDetailsResponse(BillingResult result, QueryProductDetailsResult details) {
                        onResponse(productType, result, details);
                    }
                };
            }

            synchronized void onResponse(String productType, BillingResult billingResult, QueryProductDetailsResult queryProductDetailsResult) {
                if (ProductType.INAPP.equals(productType)) {
                    inappResult = billingResult;
                } else {
                    subsResult = billingResult;
                }
                boolean success = billingResult.getResponseCode() == BillingResponseCode.OK;
                List<ProductDetails> productDetails = queryProductDetailsResult.getProductDetailsList();
                if (productDetails != null && !productDetails.isEmpty()) {
                    // cache products (cache will be used to speed up buying)
                    for (ProductDetails pd : productDetails) {
                        if (pd != null) {
                            IapGooglePlay.this.products.put(pd.getProductId(), pd);
                            if (success) {
                                unresolvedProductIds.remove(pd.getProductId());
                                if (firstSuccess == null) {
                                    firstSuccess = billingResult;
                                }
                            }
                        }
                    }
                    // add to list of all product details
                    allProductDetails.addAll(productDetails);
                }

                List<UnfetchedProduct> unfetchedProducts = queryProductDetailsResult.getUnfetchedProductList();
                if (unfetchedProducts != null && !unfetchedProducts.isEmpty()) {
                    allUnfetchedProducts.addAll(unfetchedProducts);
                    if (success) {
                        // NO_ELIGIBLE_OFFER identifies the product. PRODUCT_NOT_FOUND may still match the other type.
                        for (UnfetchedProduct product : unfetchedProducts) {
                            if (product != null && product.getStatusCode() == UnfetchedProduct.StatusCode.NO_ELIGIBLE_OFFER) {
                                unresolvedProductIds.remove(product.getProductId());
                            }
                        }
                    }
                }

                if (inappResult == null || subsResult == null) {
                    return;
                }
                // Prefer INAPP on equal priority so the code and message are stable in either callback order.
                BillingResult result = productLookupErrorPriority(inappResult) >= productLookupErrorPriority(subsResult)
                    ? inappResult : subsResult;
                // Keep available products unless the other lookup could still have found a missing ID.
                if (firstSuccess != null && (result.getResponseCode() == BillingResponseCode.OK ||
                    result.getResponseCode() == BillingResponseCode.ITEM_UNAVAILABLE || unresolvedProductIds.isEmpty())) {
                    result = firstSuccess;
                }
                listener.onProductDetailsResponse(result, QueryProductDetailsResult.create(allProductDetails, allUnfetchedProducts));
            }
        }

        // we don't know if a product is a subscription or inapp product type
        // instread we create two product lists from the same set of products and use INAPP for one and SUBS for the other
        List<Product> inappProductList = new ArrayList();
        List<Product> subsProductList = new ArrayList();
        for (String productId : productList) {
            inappProductList.add(Product.newBuilder().setProductId(productId).setProductType(ProductType.INAPP).build());
            subsProductList.add(Product.newBuilder().setProductId(productId).setProductType(ProductType.SUBS).build());
        }

        // do one query per product type
        final QueryProductDetailsParams inappParams = QueryProductDetailsParams.newBuilder().setProductList(inappProductList).build();
        final QueryProductDetailsParams subsParams = QueryProductDetailsParams.newBuilder().setProductList(subsProductList).build();
        ProductDetailsQueries queries = new ProductDetailsQueries();
        billingClient.queryProductDetailsAsync(inappParams, queries.listenerFor(ProductType.INAPP));
        billingClient.queryProductDetailsAsync(subsParams, queries.listenerFor(ProductType.SUBS));
    }

    /**
     * Called from Lua.
     */
    public void listItems(final String products, final IListProductsListener productsListener, final long commandPtr) {
        Log.d(TAG, "listItems()");

        // create list of product ids from comma separated string
        List<String> productList = new ArrayList<String>();
        for (String p : products.split(",")) {
            if (p.trim().length() > 0) {
                productList.add(p);
            }
        }

        queryProductDetailsAsync(productList, new ProductDetailsResponseListener() {
            @Override
            public void onProductDetailsResponse(BillingResult billingResult, QueryProductDetailsResult queryProductDetailsResult) {
                List<ProductDetails> productDetails = queryProductDetailsResult.getProductDetailsList();
                JSONArray a = new JSONArray();
                if ((billingResult.getResponseCode() == BillingResponseCode.OK) && (productDetails != null) && !productDetails.isEmpty()) {
                    for (ProductDetails pd : productDetails) {
                        if (pd != null) {
                            a.put(convertProductDetails(pd));
                        }
                    }
                }
                else {
                    Log.e(TAG, "Unable to list products: " + billingResult.getDebugMessage());
                }
                productsListener.onProductsResult(billingResultToDefoldResponse(billingResult), a.toString(), commandPtr, true, billingResult.getResponseCode(), billingResult.getDebugMessage());
            }
        });
    }

    /**
     * Called from Lua.
     */
    public void restore(final IRestoreListener listener, final long requestId) {
        Log.d(TAG, "restore()");
        if (requestId == 0) {
            processPendingConsumables(listener);
            return;
        }
        IPurchaseListener purchaseListener = (code, data, hasBillingResult, billingCode, billingMessage) ->
            listener.onPurchaseResult(code, data, requestId, hasBillingResult, billingCode, billingMessage);
        queryPurchases(purchaseListener, listener, requestId);
    }
}
