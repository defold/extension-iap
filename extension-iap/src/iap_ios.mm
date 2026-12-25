#if defined(DM_PLATFORM_IOS)

#include <dmsdk/sdk.h>

#include "iap.h"
#include "iap_private.h"

#import <Foundation/Foundation.h>
#import <StoreKit/StoreKit.h>

#define LIB_NAME "iap"

struct IAP;

@interface SKPaymentTransactionObserver : NSObject<SKPaymentTransactionObserver>
{
    IAP* _iap;
    uint64_t _restoreRequestId;
    int32_t _restoredTransactions;
    NSMutableSet* _pendingRestoreIds;
    NSMutableSet* _restoreIdsAwaitingRemoval;
    bool _drainingRestore;
}
    - (bool)bindSession:(IAP*)iap;
    - (void)startNextRestore;
@end

struct IAPCountryRequest
{
    dmScript::LuaCallbackInfo* m_Callback;
    NSInvocationOperation*     m_Operation;
};

struct IAP
{
    IAP()
    {
        memset(this, 0, sizeof(*this));
        m_AutoFinishTransactions = true;
    }
    int                             m_Version;
    bool                            m_AutoFinishTransactions;
    NSMutableDictionary*            m_PendingTransactions;
    dmScript::LuaCallbackInfo*      m_Listener;
    dmScript::LuaCallbackInfo*      m_CallingListener;
    IAPRequests                     m_RestoreRequests;
    bool                            m_Restoring;
    IAPCommandQueue                 m_CommandQueue;
    IAPCommandQueue                 m_ObservableQueue;
    SKPaymentTransactionObserver*   m_Observer;
    NSOperationQueue*               m_CountryQueue;
    dmArray<IAPCountryRequest>      m_CountryRequests;
};

IAP g_IAP;


// The payload of the purchasing commands
struct IAPProduct
{
    const char* ident;
    const char* title;
    const char* description;
    float       price;
    const char* price_string;
    const char* currency_code;
};

struct IAPResponse
{
    const char*         error; // optional
    int32_t             error_code; // only valid if error is set
    dmArray<IAPProduct> m_Products;

    IAPResponse() {
        memset(this, 0, sizeof(*this));
    }
};

struct IAPTransaction
{
    const char*     ident;
    int32_t         state;
    const char*     date;
    const char*     trans_ident; // optional
    const char*     receipt; // optional
    uint32_t        receipt_length;
    const char*     original_trans; // optional
    const char*     error; // optional
    int32_t         error_code; // only valid if error is set
    IAPTransaction* m_OriginalTransaction;

    IAPTransaction() {
        memset(this, 0, sizeof(*this));
    }
};

static void IAP_FreeProduct(IAPProduct* product)
{
    free((void*)product->ident);
    free((void*)product->title);
    free((void*)product->description);
    free((void*)product->price_string);
    free((void*)product->currency_code);
}

static void IAP_FreeTransaction(IAPTransaction* transaction)
{
    if (transaction->m_OriginalTransaction) {
        IAP_FreeTransaction(transaction->m_OriginalTransaction);
    }
    free((void*)transaction->ident);
    free((void*)transaction->date);
    free((void*)transaction->trans_ident);
    free((void*)transaction->receipt);
    free((void*)transaction->original_trans);
    free((void*)transaction->error);
    delete transaction;
}


@interface SKProductsRequestDelegate : NSObject<SKProductsRequestDelegate>
    @property dmScript::LuaCallbackInfo* m_Callback;
    @property (assign) SKProductsRequest* m_Request;
    @property int m_Version;
@end

@implementation SKProductsRequestDelegate
- (void)productsRequest:(SKProductsRequest *)request didReceiveResponse:(SKProductsResponse *)response{

    if (self.m_Version != g_IAP.m_Version) {
        dmLogWarning("Received products but the extension has been restarted")
        return;
    }

    NSArray* skProducts = response.products;

    IAPResponse* iap_response = new IAPResponse;
    for (SKProduct * p in skProducts) {

        IAPProduct product = {0};
        product.ident           = strdup([p.productIdentifier UTF8String]);
        if (p.localizedTitle) {
            product.title       = strdup([p.localizedTitle UTF8String]);
        }
        else {
            dmLogWarning("Product %s has no localizedTitle", [p.productIdentifier UTF8String]);
            product.title       = strdup("");
        }
        if (p.localizedDescription) {
            product.description = strdup([p.localizedDescription UTF8String]);
        }
        else {
            dmLogWarning("Product %s has no localizedDescription", [p.productIdentifier UTF8String]);
            product.description = strdup("");
        }
        product.currency_code   = strdup([[p.priceLocale objectForKey:NSLocaleCurrencyCode] UTF8String]);
        product.price           = p.price.floatValue;

        NSNumberFormatter *formatter = [[[NSNumberFormatter alloc] init] autorelease];
        [formatter setNumberStyle: NSNumberFormatterCurrencyStyle];
        [formatter setLocale: p.priceLocale];
        NSString* price_string = [formatter stringFromNumber: p.price];
        product.price_string = strdup([price_string UTF8String]);

        if (iap_response->m_Products.Full()) {
            iap_response->m_Products.OffsetCapacity(2);
        }
        iap_response->m_Products.Push(product);
    }


    IAPCommand cmd;
    cmd.m_Command = IAP_PRODUCT_RESULT;
    cmd.m_Callback = self.m_Callback;
    cmd.m_Data = iap_response;
    IAP_Queue_Push(&g_IAP.m_CommandQueue, &cmd);
}

static void HandleProductResult(IAPCommand* cmd)
{

    IAPResponse* response = (IAPResponse*)cmd->m_Data;

    if (!dmScript::IsCallbackValid(cmd->m_Callback)) {
        dmLogError("No callback set");
        delete response;
        return;
    }

    lua_State* L = dmScript::GetCallbackLuaContext(cmd->m_Callback);
    int top = lua_gettop(L);

    if (!dmScript::SetupCallback(cmd->m_Callback))
    {
        assert(top == lua_gettop(L));
        delete response;
        return;
    }

    lua_newtable(L);

    for (uint32_t i = 0; i < response->m_Products.Size(); ++i) {
        IAPProduct* product = &response->m_Products[i];

        lua_pushstring(L, product->ident);
        lua_newtable(L);

        lua_pushstring(L, product->ident);
        lua_setfield(L, -2, "ident");
        lua_pushstring(L, product->title);
        lua_setfield(L, -2, "title");
        lua_pushstring(L, product->description);
        lua_setfield(L, -2, "description");
        lua_pushnumber(L, product->price);
        lua_setfield(L, -2, "price");
        lua_pushstring(L, product->price_string);
        lua_setfield(L, -2, "price_string");
        lua_pushstring(L, product->currency_code);
        lua_setfield(L, -2, "currency_code");

        lua_rawset(L, -3);

        IAP_FreeProduct(product);
    }
    lua_pushnil(L);

    dmScript::PCall(L, 3, 0);

    dmScript::TeardownCallback(cmd->m_Callback);
    dmScript::DestroyCallback(cmd->m_Callback);

    delete response;
    assert(top == lua_gettop(L));
}

- (void)request:(SKRequest *)request didFailWithError:(NSError *)error{
    dmLogWarning("SKProductsRequest failed: %s", [error.localizedDescription UTF8String]);

    IAPResponse* response = new IAPResponse;
    response->error = strdup([error.localizedDescription UTF8String]);
    response->error_code = REASON_UNSPECIFIED;

    IAPCommand cmd;
    cmd.m_Command = IAP_PRODUCT_RESULT;
    cmd.m_Callback = self.m_Callback;
    cmd.m_Data = response;

    IAP_Queue_Push(&g_IAP.m_CommandQueue, &cmd);
}

- (void)requestDidFinish:(SKRequest *)request
{
    [self.m_Request release];
    [self release];
}

@end

static void CopyTransaction(SKPaymentTransaction* transaction, IAPTransaction* out)
{
    if (transaction.transactionState == SKPaymentTransactionStateFailed) {
        out->error = strdup([transaction.error.localizedDescription UTF8String]);
        out->error_code = transaction.error.code == SKErrorPaymentCancelled ? REASON_USER_CANCELED : REASON_UNSPECIFIED;
    } else {
        out->error = 0;
    }

    NSDateFormatter *dateFormatter = [[[NSDateFormatter alloc] init] autorelease];
    [dateFormatter setLocale: [NSLocale localeWithLocaleIdentifier:@"en_US_POSIX"]];
    [dateFormatter setDateFormat:@"yyyy-MM-dd'T'HH:mm:ssZZZ"];

    out->ident = strdup([transaction.payment.productIdentifier UTF8String]);


    if (transaction.transactionDate)
        out->date  = strdup([[dateFormatter stringFromDate: transaction.transactionDate] UTF8String]);
    out->state = transaction.transactionState;

    if (transaction.transactionState == SKPaymentTransactionStatePurchased ||
        transaction.transactionState == SKPaymentTransactionStateRestored) {
        const char* identifier = [transaction.transactionIdentifier UTF8String];
        if (identifier)
            out->trans_ident = strdup(identifier);
    }

    if (transaction.transactionState == SKPaymentTransactionStatePurchased) {
        NSURL *receiptURL = [[NSBundle mainBundle] appStoreReceiptURL];
        NSData *receiptData = [NSData dataWithContentsOfURL:receiptURL];
        out->receipt_length = receiptData.length;
        out->receipt = (const char*)malloc(out->receipt_length);
        memcpy((void*)out->receipt, receiptData.bytes, out->receipt_length);
    }

    if (transaction.transactionState == SKPaymentTransactionStateRestored && transaction.originalTransaction) {
        out->m_OriginalTransaction = new IAPTransaction;
        CopyTransaction(transaction.originalTransaction, out->m_OriginalTransaction);
    }
}

static void PushTransaction(lua_State* L, IAPTransaction* transaction)
{
    // first argument to the callback
    lua_newtable(L);

    lua_pushstring(L, transaction->ident);
    lua_setfield(L, -2, "ident");
    lua_pushnumber(L, transaction->state);
    lua_setfield(L, -2, "state");
    if (transaction->date) {
        lua_pushstring(L, transaction->date);
        lua_setfield(L, -2, "date");
    }

    if (transaction->trans_ident) {
        lua_pushstring(L, transaction->trans_ident);
        lua_setfield(L, -2, "trans_ident");
    }
    if (transaction->receipt) {
        lua_pushlstring(L, transaction->receipt, transaction->receipt_length);
        lua_setfield(L, -2, "receipt");
    }

    if (transaction->m_OriginalTransaction) {
        lua_pushstring(L, "original_trans");
        PushTransaction(L, transaction->m_OriginalTransaction);
        lua_rawset(L, -3);
    }
}


static bool HandlePurchaseResult(IAPTransaction* transaction)
{
    // The listener may have been replaced since StoreKit queued this transaction.
    dmScript::LuaCallbackInfo* callback = g_IAP.m_Listener;
    if (!callback || !dmScript::IsCallbackValid(callback)) {
        return false;
    }

    lua_State* L = dmScript::GetCallbackLuaContext(callback);
    DM_LUA_STACK_CHECK(L, 0);
    if (!dmScript::SetupCallback(callback)) {
        return false;
    }

    PushTransaction(L, transaction);

    // Second argument to callback
    if (transaction->error) {
        IAP_PushError(L, transaction->error, transaction->error_code);
    } else {
        lua_pushnil(L);
    }

    g_IAP.m_CallingListener = callback;
    const int status = dmScript::PCall(L, 3, 0);
    dmScript::TeardownCallback(callback);
    g_IAP.m_CallingListener = 0;
    if (callback != g_IAP.m_Listener) {
        dmScript::DestroyCallback(callback);
    }
    return status == 0;
}

@implementation SKPaymentTransactionObserver

- (instancetype)init
{
    self = [super init];
    if (self) {
        _pendingRestoreIds = [[NSMutableSet alloc] init];
        _restoreIdsAwaitingRemoval = [[NSMutableSet alloc] init];
    }
    return self;
}

- (void)dealloc
{
    [_pendingRestoreIds release];
    [_restoreIdsAwaitingRemoval release];
    [super dealloc];
}

// Keep observing both outstanding restores and removals across sys.reboot().
// Only an unfinished native restore needs to delay the next request.
- (bool)bindSession:(IAP*)iap
{
    @synchronized(self) {
        _iap = iap;
        if (iap) {
            iap->m_Restoring = _drainingRestore;
        } else if (_restoreRequestId) {
            _drainingRestore = true;
            _restoreRequestId = 0;
            _restoredTransactions = 0;
        }
        return _drainingRestore || _restoreIdsAwaitingRemoval.count != 0;
    }
}

// Called under the observer lock. A foreground update can replay an unfinished
// transaction in a new object, including while Lua is waiting for a queued result.
- (bool)acceptRestoreUpdate:(SKPaymentTransaction*)transaction fromStoreKit:(bool)fromStoreKit
{
    NSString* identifier = transaction.transactionIdentifier;
    // Explicit scans can recover skipped restores, but finishTransaction is
    // asynchronous and the queue can still include IDs we already finished.
    if (identifier.length && [_restoreIdsAwaitingRemoval containsObject:identifier])
        return false;
    if (!fromStoreKit) {
        // A new restore can appear in the queue before updatedTransactions.
        // Leave it for the observer to deliver and count against the request.
        if (_restoreRequestId || _drainingRestore)
            return identifier.length && [_pendingRestoreIds containsObject:identifier];
        return true;
    }

    if (identifier.length) {
        if (_iap && _iap->m_Restoring && [_pendingRestoreIds containsObject:identifier])
            return false;
        [_pendingRestoreIds addObject:identifier];
    }
    if (_drainingRestore)
        return false;
    if (_restoreRequestId) {
        // Count before delivery so a missing ID or listener reports an error.
        ++_restoredTransactions;
        return identifier.length != 0;
    }
    return true;
}

- (void)processTransactions:(NSArray*)updates fromStoreKit:(bool)fromStoreKit
{
    @synchronized(self) {
        // Take the scan snapshot under the same lock as removedTransactions.
        NSArray* transactions = fromStoreKit ? updates : [SKPaymentQueue defaultQueue].transactions;
        IAP* iap = _iap;
        for (SKPaymentTransaction* transaction in transactions) {
            const bool restored = transaction.transactionState == SKPaymentTransactionStateRestored;
            if (restored && ![self acceptRestoreUpdate:transaction fromStoreKit:fromStoreKit])
                continue;
            if (!iap)
                continue;
            if ((!iap->m_AutoFinishTransactions) && (transaction.transactionState == SKPaymentTransactionStatePurchased)) {
                NSData *data = [transaction.transactionIdentifier dataUsingEncoding:NSUTF8StringEncoding];
                uint64_t trans_id_hash = dmHashBuffer64((const char*) [data bytes], [data length]);
                [iap->m_PendingTransactions setObject:transaction forKey:[NSNumber numberWithInteger:trans_id_hash] ];
            }

            if (!iap->m_Listener)
                continue;

            IAPTransaction* iap_transaction = new IAPTransaction;
            CopyTransaction(transaction, iap_transaction);

            IAPCommand cmd;
            cmd.m_Command = IAP_PURCHASE_RESULT;
            cmd.m_RequestId = restored && fromStoreKit ? _restoreRequestId : 0;
            cmd.m_Data = iap_transaction;
            IAP_Queue_Push(&iap->m_ObservableQueue, &cmd);

            switch (transaction.transactionState)
            {
                case SKPaymentTransactionStatePurchased:
                    if (iap->m_AutoFinishTransactions) {
                        [[SKPaymentQueue defaultQueue] finishTransaction:transaction];
                    }
                    break;
                case SKPaymentTransactionStateFailed:
                    [[SKPaymentQueue defaultQueue] finishTransaction:transaction];
                    break;
                case SKPaymentTransactionStateRestored: {
                    NSString* identifier = transaction.transactionIdentifier;
                    if (identifier.length) {
                        [_pendingRestoreIds removeObject:identifier];
                        [_restoreIdsAwaitingRemoval addObject:identifier];
                    }
                    [[SKPaymentQueue defaultQueue] finishTransaction:transaction];
                    break;
                }
                default:
                    break;
            }
        }
    }
}

- (void)paymentQueue:(SKPaymentQueue*)queue updatedTransactions:(NSArray*)transactions
{
    [self processTransactions:transactions fromStoreKit:true];
}

- (void)paymentQueue:(SKPaymentQueue*)queue removedTransactions:(NSArray*)transactions
{
    @synchronized(self) {
        for (SKPaymentTransaction* transaction in transactions) {
            if (transaction.transactionState == SKPaymentTransactionStateRestored && transaction.transactionIdentifier) {
                [_pendingRestoreIds removeObject:transaction.transactionIdentifier];
                [_restoreIdsAwaitingRemoval removeObject:transaction.transactionIdentifier];
            }
        }
    }
}

// Engine thread only. Keep m_Restoring set through Lua dispatch so a retry
// queues behind the request whose completion is being delivered.
- (void)startNextRestore
{
    SKPaymentQueue* queue = [SKPaymentQueue defaultQueue];
    @synchronized(self) {
        assert(!_drainingRestore && !_restoreRequestId);
        _restoreRequestId = _iap->m_RestoreRequests.FirstId();
        _iap->m_Restoring = _restoreRequestId != 0;
        if (!_restoreRequestId)
            return;

        // Include transactions that predate this observer. Each fresh restore
        // has its own ID even when it restores the same original purchase.
        for (SKPaymentTransaction* transaction in queue.transactions) {
            if (transaction.transactionState != SKPaymentTransactionStateRestored)
                continue;
            NSString* identifier = transaction.transactionIdentifier;
            if (identifier.length && ![_restoreIdsAwaitingRemoval containsObject:identifier])
                [_pendingRestoreIds addObject:identifier];
        }
        _restoredTransactions = 0;
    }
    [queue restoreCompletedTransactions];
}

- (void)queueRestoreResult:(BillingResponse)result
{
    @synchronized(self) {
        if (!_drainingRestore && !_restoreRequestId) {
            return;
        }
        _drainingRestore = false;
        IAP* iap = _iap;
        if (!iap) {
            return;
        }
        // Use the purchase FIFO even when all notifications arrive within one frame.
        IAPCommand cmd;
        cmd.m_Command = IAP_RESTORE_RESULT;
        cmd.m_RequestId = _restoreRequestId;
        _restoreRequestId = 0;
        cmd.m_ResponseCode = result;
        cmd.m_TransactionCount = _restoredTransactions;
        IAP_Queue_Push(&iap->m_ObservableQueue, &cmd);
    }
}

- (void)paymentQueueRestoreCompletedTransactionsFinished:(SKPaymentQueue*)queue
{
    [self queueRestoreResult:BILLING_RESPONSE_RESULT_OK];
}

- (void)paymentQueue:(SKPaymentQueue*)queue restoreCompletedTransactionsFailedWithError:(NSError*)error
{
    const bool canceled = [error.domain isEqualToString:SKErrorDomain] && error.code == SKErrorPaymentCancelled;
    [self queueRestoreResult:canceled ? BILLING_RESPONSE_RESULT_USER_CANCELED : BILLING_RESPONSE_RESULT_ERROR];
}
@end

static int IAP_ProcessPendingTransactions(lua_State* L)
{
    [g_IAP.m_Observer processTransactions:nil fromStoreKit:false];
    return 0;
}

static int IAP_List(lua_State* L)
{
    int top = lua_gettop(L);

    NSCountedSet* product_identifiers = [[[NSCountedSet alloc] init] autorelease];

    luaL_checktype(L, 1, LUA_TTABLE);
    lua_pushnil(L);
    while (lua_next(L, 1) != 0) {
        const char* p = luaL_checkstring(L, -1);
        [product_identifiers addObject: [NSString stringWithUTF8String: p]];
        lua_pop(L, 1);
    }

    SKProductsRequest* products_request = [[SKProductsRequest alloc] initWithProductIdentifiers: product_identifiers];
    SKProductsRequestDelegate* delegate = [SKProductsRequestDelegate alloc];

    delegate.m_Callback = dmScript::CreateCallback(L, 2);
    delegate.m_Request = products_request;
    delegate.m_Version = g_IAP.m_Version;
    products_request.delegate = delegate;
    [products_request start];

    assert(top == lua_gettop(L));
    return 0;
}

static int IAP_Buy(lua_State* L)
{
    int top = lua_gettop(L);

    const char* id = luaL_checkstring(L, 1);
    SKMutablePayment* payment = [[SKMutablePayment alloc] init];
    payment.productIdentifier = [NSString stringWithUTF8String: id];
    payment.quantity = 1;

    [[SKPaymentQueue defaultQueue] addPayment:payment];
    [payment release];

    assert(top == lua_gettop(L));
    return 0;
}

static int IAP_Finish(lua_State* L)
{
    if(g_IAP.m_AutoFinishTransactions)
    {
        dmLogWarning("Calling iap.finish when autofinish transactions is enabled. Ignored.");
        return 0;
    }

    int top = lua_gettop(L);

    luaL_checktype(L, 1, LUA_TTABLE);

    lua_getfield(L, -1, "state");
    if (lua_isnumber(L, -1))
    {
        if(lua_tointeger(L, -1) != SKPaymentTransactionStatePurchased)
        {
            dmLogError("Transaction error. Invalid transaction state for transaction finish (must be iap.TRANS_STATE_PURCHASED).");
            lua_pop(L, 1);
            assert(top == lua_gettop(L));
            return 0;
        }
    }
    lua_pop(L, 1);

    lua_getfield(L, -1, "trans_ident");
    if (!lua_isstring(L, -1)) {
        dmLogError("Transaction error. Invalid transaction data for transaction finish, does not contain 'trans_ident' key.");
        lua_pop(L, 1);
    }
    else
    {
          const char *str = lua_tostring(L, -1);
          uint64_t trans_ident_hash = dmHashBuffer64(str, strlen(str));
          lua_pop(L, 1);
          SKPaymentTransaction * transaction = [g_IAP.m_PendingTransactions objectForKey:[NSNumber numberWithInteger:trans_ident_hash]];
          if(transaction == 0x0) {
              dmLogError("Transaction error. Invalid trans_ident value for transaction finish.");
          } else {
              [[SKPaymentQueue defaultQueue] finishTransaction:transaction];
              [g_IAP.m_PendingTransactions removeObjectForKey:[NSNumber numberWithInteger:trans_ident_hash]];
          }
    }

    assert(top == lua_gettop(L));
    return 0;
}

static int IAP_Restore(lua_State* L)
{
    DM_LUA_STACK_CHECK(L, 1);
    // StoreKit has no request IDs. Serialize all restores, including callback-free calls.
    g_IAP.m_RestoreRequests.Add(IAP_CreateRestoreCallback(L));
    if (!g_IAP.m_Restoring) {
        [g_IAP.m_Observer startNextRestore];
    }
    lua_pushboolean(L, 1);
    return 1;
}

static int IAP_SetListener(lua_State* L)
{
    IAP* iap = &g_IAP;
    dmScript::LuaCallbackInfo* previous = iap->m_Listener;
    dmScript::LuaCallbackInfo* listener = dmScript::CreateCallback(L, 1);
    @synchronized(iap->m_Observer) {
        iap->m_Listener = listener;
    }
    // A listener can replace itself. In that case HandlePurchaseResult owns teardown.
    if (previous && previous != iap->m_CallingListener) {
        dmScript::DestroyCallback(previous);
    }
    return 0;
}

static int IAP_Acknowledge(lua_State* L)
{
    return 0;
}

static int IAP_GetProviderId(lua_State* L)
{
    lua_pushinteger(L, PROVIDER_ID_APPLE);
    return 1;
}

static int IAP_GetCountry(lua_State* L)
{
    IAPCountryRequest request = { dmScript::CreateCallback(L, 1), nil };
    if (!request.m_Callback) {
        return 0;
    }

    if (@available(iOS 13.0, *)) {
        if (!g_IAP.m_CountryQueue) {
            g_IAP.m_CountryQueue = [[NSOperationQueue alloc] init];
        }
        // StoreKit's synchronous storefront lookup can block the game thread.
        request.m_Operation = [[NSInvocationOperation alloc] initWithTarget:[SKPaymentQueue defaultQueue]
                                                                   selector:@selector(storefront) object:nil];
        [g_IAP.m_CountryQueue addOperation:request.m_Operation];
    }
    if (g_IAP.m_CountryRequests.Full()) {
        g_IAP.m_CountryRequests.OffsetCapacity(4);
    }
    g_IAP.m_CountryRequests.Push(request);
    return 0;
}

static void UpdateCountryRequests()
{
    for (uint32_t i = g_IAP.m_CountryRequests.Size(); i > 0; --i) {
        IAPCountryRequest request = g_IAP.m_CountryRequests[i - 1];
        if (request.m_Operation && !request.m_Operation.finished) {
            continue;
        }
        g_IAP.m_CountryRequests.EraseSwap(i - 1);

        if (@available(iOS 13.0, *)) {
            SKStorefront* storefront = request.m_Operation.result;
            IAP_FinishCountryRequest(request.m_Callback, storefront.countryCode.UTF8String, "App Store storefront is unavailable");
        } else {
            IAP_FinishCountryRequest(request.m_Callback, 0, "Store country requires iOS 13 or later");
        }
        [request.m_Operation release];
    }
}

static const luaL_reg IAP_methods[] =
{
    {"list", IAP_List},
    {"buy", IAP_Buy},
    {"finish", IAP_Finish},
    {"acknowledge", IAP_Acknowledge},
    {"restore", IAP_Restore},
    {"set_listener", IAP_SetListener},
    {"get_provider_id", IAP_GetProviderId},
    {"get_country", IAP_GetCountry},
    {"process_pending_transactions", IAP_ProcessPendingTransactions},
    {0, 0}
};

static dmExtension::Result InitializeIAP(dmExtension::Params* params)
{
    g_IAP.m_AutoFinishTransactions = dmConfigFile::GetInt(params->m_ConfigFile, "iap.auto_finish_transactions", 1) == 1;
    g_IAP.m_PendingTransactions = [[NSMutableDictionary alloc]initWithCapacity:2];
    g_IAP.m_Version++;

    IAP_Queue_Create(&g_IAP.m_CommandQueue);
    IAP_Queue_Create(&g_IAP.m_ObservableQueue);

    lua_State*L = params->m_L;
    int top = lua_gettop(L);
    luaL_register(L, LIB_NAME, IAP_methods);

    // ensure ios payment constants values corresponds to iap constants.
    assert((int)TRANS_STATE_PURCHASING == (int)SKPaymentTransactionStatePurchasing);
    assert((int)TRANS_STATE_PURCHASED == (int)SKPaymentTransactionStatePurchased);
    assert((int)TRANS_STATE_FAILED == (int)SKPaymentTransactionStateFailed);
    assert((int)TRANS_STATE_RESTORED == (int)SKPaymentTransactionStateRestored);

    IAP_PushConstants(L, true);

    lua_pop(L, 1);
    assert(top == lua_gettop(L));

    const bool add_observer = !g_IAP.m_Observer;
    if (add_observer) {
        g_IAP.m_Observer = [[SKPaymentTransactionObserver alloc] init];
    }
    [g_IAP.m_Observer bindSession:&g_IAP];
    if (add_observer) {
        [[SKPaymentQueue defaultQueue] addTransactionObserver:g_IAP.m_Observer];
    }

    return dmExtension::RESULT_OK;
}

static void IAP_OnCommand(IAPCommand* cmd, void*)
{
    switch (cmd->m_Command)
    {
    case IAP_PRODUCT_RESULT:
        HandleProductResult(cmd);
        break;
    case IAP_PURCHASE_RESULT:
    {
        IAPTransaction* transaction = (IAPTransaction*)cmd->m_Data;
        if (HandlePurchaseResult(transaction)) {
            g_IAP.m_RestoreRequests.RecordDelivery(cmd->m_RequestId);
        }
        IAP_FreeTransaction(transaction);
        break;
    }
    case IAP_RESTORE_RESULT:
        // ID zero only unblocks the queue after an abandoned restore.
        if (!cmd->m_RequestId || g_IAP.m_RestoreRequests.FinishRestore(cmd)) {
            [g_IAP.m_Observer startNextRestore];
        }
        break;

    default:
        assert(false);
    }
}

static dmExtension::Result UpdateIAP(dmExtension::Params* params)
{
    UpdateCountryRequests();
    IAP_Queue_Flush(&g_IAP.m_CommandQueue, IAP_OnCommand, 0);
    if (g_IAP.m_Observer) {
        IAP_Queue_Flush(&g_IAP.m_ObservableQueue, IAP_OnCommand, 0);
    }
    return dmExtension::RESULT_OK;
}

static void RemoveTransactionObserver()
{
    if (g_IAP.m_Observer) {
        [[SKPaymentQueue defaultQueue] removeTransactionObserver:g_IAP.m_Observer];
        [g_IAP.m_Observer release];
        g_IAP.m_Observer = nil;
    }
}

static dmExtension::Result AppFinalizeIAP(dmExtension::AppParams* params)
{
    if (dmExtension::AppParamsGetAppExitCode(params) != dmExtension::APP_EXIT_CODE_REBOOT) {
        RemoveTransactionObserver();
    }
    return dmExtension::RESULT_OK;
}

static dmExtension::Result FinalizeIAP(dmExtension::Params* params)
{
    // Wait for in-flight StoreKit notifications and detach before destroying the queue.
    if (g_IAP.m_Observer && ![g_IAP.m_Observer bindSession:0]) {
        RemoveTransactionObserver();
    }
    for (uint32_t i = 0; i < g_IAP.m_ObservableQueue.m_Commands.Size(); ++i) {
        IAPCommand& cmd = g_IAP.m_ObservableQueue.m_Commands[i];
        if (cmd.m_Command == IAP_PURCHASE_RESULT) {
            IAP_FreeTransaction((IAPTransaction*)cmd.m_Data);
        }
    }
    g_IAP.m_ObservableQueue.m_Commands.SetCapacity(0);
    g_IAP.m_RestoreRequests.Clear();
    g_IAP.m_Restoring = false;

    [g_IAP.m_CountryQueue cancelAllOperations];
    [g_IAP.m_CountryQueue release];
    g_IAP.m_CountryQueue = nil;
    for (uint32_t i = 0; i < g_IAP.m_CountryRequests.Size(); ++i) {
        dmScript::DestroyCallback(g_IAP.m_CountryRequests[i].m_Callback);
        [g_IAP.m_CountryRequests[i].m_Operation release];
    }
    g_IAP.m_CountryRequests.SetCapacity(0);

    if (g_IAP.m_Listener)
    {
        dmScript::DestroyCallback(g_IAP.m_Listener);
    }

    g_IAP.m_Listener = 0;

    if (g_IAP.m_PendingTransactions) {
         [g_IAP.m_PendingTransactions release];
         g_IAP.m_PendingTransactions = 0;
    }

    IAP_Queue_Destroy(&g_IAP.m_CommandQueue);
    IAP_Queue_Destroy(&g_IAP.m_ObservableQueue);

    return dmExtension::RESULT_OK;
}


DM_DECLARE_EXTENSION(IAPExt, "IAP", 0, AppFinalizeIAP, InitializeIAP, UpdateIAP, 0, FinalizeIAP)

#endif // DM_PLATFORM_IOS
