#if defined(DM_PLATFORM_ANDROID)

#include <dmsdk/sdk.h>
#include <dmsdk/dlib/android.h>

#include <stdlib.h>
#include <unistd.h>
#include "iap.h"
#include "iap_private.h"

#define LIB_NAME "iap"

struct IAPPendingRequest
{
    uint64_t m_Id;
    dmScript::LuaCallbackInfo* m_Callback;
    int32_t m_DeliveredTransactions;
};

struct IAP
{
    IAP()
    {
        memset(this, 0, sizeof(*this));
        m_autoFinishTransactions = true;
        m_ProviderId = PROVIDER_ID_GOOGLE;
    }
    bool            m_autoFinishTransactions;
    int             m_ProviderId;

    dmScript::LuaCallbackInfo* m_Listener;

    jobject         m_IAP;
    jobject         m_IAPJNI;
    jmethodID       m_List;
    jmethodID       m_GetCountry;
    jmethodID       m_Stop;
    jmethodID       m_Invalidate;
    jmethodID       m_Buy;
    jmethodID       m_Restore;
    jmethodID       m_ProcessPendingConsumables;
    jmethodID       m_AcknowledgeTransaction;
    jmethodID       m_FinishTransaction;

    IAPCommandQueue m_CommandQueue;
    dmArray<IAPPendingRequest> m_PendingRequests;
    uint64_t m_NextRequestId;
};

static IAP g_IAP;

static uint64_t AddPendingRequest(lua_State* L, int callback_index)
{
    dmScript::LuaCallbackInfo* callback = dmScript::CreateCallback(L, callback_index);
    if (!callback)
    {
        return 0;
    }
    IAPPendingRequest request = { ++g_IAP.m_NextRequestId, callback, 0 };
    if (g_IAP.m_PendingRequests.Full())
    {
        g_IAP.m_PendingRequests.OffsetCapacity(4);
    }
    g_IAP.m_PendingRequests.Push(request);
    return request.m_Id;
}

static int IAP_ProcessPendingTransactions(lua_State* L)
{
    DM_LUA_STACK_CHECK(L, 0);

    dmAndroid::ThreadAttacher threadAttacher;
    JNIEnv* env = threadAttacher.GetEnv();
    env->CallVoidMethod(g_IAP.m_IAP, g_IAP.m_ProcessPendingConsumables, g_IAP.m_IAPJNI);

    return 0;
}

static int IAP_List(lua_State* L)
{
    DM_LUA_STACK_CHECK(L, 0);

    luaL_checktype(L, 2, LUA_TFUNCTION);
    char* buf = IAP_List_CreateBuffer(L);
    if( buf == 0 )
    {
        return 0;
    }

    uint64_t request_id = AddPendingRequest(L, 2);
    if (request_id)
    {
        dmAndroid::ThreadAttacher threadAttacher;
        JNIEnv* env = threadAttacher.GetEnv();

        jstring products = env->NewStringUTF(buf);
        env->CallVoidMethod(g_IAP.m_IAP, g_IAP.m_List, products, g_IAP.m_IAPJNI, (jlong)request_id);
        env->DeleteLocalRef(products);
    }

    free(buf);
    return 0;
}

static int IAP_Buy(lua_State* L)
{
    DM_LUA_STACK_CHECK(L, 0);

    int top = lua_gettop(L);
    const char* id = luaL_checkstring(L, 1);
    const char* token = "";

    if (top >= 2 && lua_istable(L, 2)) {
        luaL_checktype(L, 2, LUA_TTABLE);
        lua_pushvalue(L, 2);
        lua_getfield(L, -1, "token");
        token = lua_isnil(L, -1) ? "" : luaL_checkstring(L, -1);
        lua_pop(L, 2);
    }

    dmAndroid::ThreadAttacher threadAttacher;
    JNIEnv* env = threadAttacher.GetEnv();
    jstring ids = env->NewStringUTF(id);
    jstring tokens = env->NewStringUTF(token);
    env->CallVoidMethod(g_IAP.m_IAP, g_IAP.m_Buy, ids, tokens, g_IAP.m_IAPJNI);
    env->DeleteLocalRef(ids);
    env->DeleteLocalRef(tokens);

    return 0;
}

static int IAP_Finish(lua_State* L)
{
    DM_LUA_STACK_CHECK(L, 0);

    if(g_IAP.m_autoFinishTransactions)
    {
        dmLogWarning("Calling iap.finish when autofinish transactions is enabled. Ignored.");
        return 0;
    }

    luaL_checktype(L, 1, LUA_TTABLE);

    lua_getfield(L, -1, "state");
    if (lua_isnumber(L, -1))
    {
        if(lua_tointeger(L, -1) != TRANS_STATE_PURCHASED)
        {
            dmLogError("Invalid transaction state (must be iap.TRANS_STATE_PURCHASED).");
            lua_pop(L, 1);
            return 0;
        }
    }
    lua_pop(L, 1);

    lua_getfield(L, -1, "receipt");
    if (!lua_isstring(L, -1)) {
        dmLogError("Transaction error. Invalid transaction data, does not contain 'receipt' key.");
        lua_pop(L, 1);
    }
    else
    {
        const char * receipt = lua_tostring(L, -1);
        lua_pop(L, 1);

        dmAndroid::ThreadAttacher threadAttacher;
        JNIEnv* env = threadAttacher.GetEnv();
        jstring receiptUTF = env->NewStringUTF(receipt);
        env->CallVoidMethod(g_IAP.m_IAP, g_IAP.m_FinishTransaction, receiptUTF, g_IAP.m_IAPJNI);
        env->DeleteLocalRef(receiptUTF);
    }

    return 0;
}

static int IAP_Acknowledge(lua_State* L)
{
    DM_LUA_STACK_CHECK(L, 0);

    luaL_checktype(L, 1, LUA_TTABLE);

    lua_getfield(L, -1, "state");
    if (lua_isnumber(L, -1))
    {
        if(lua_tointeger(L, -1) != TRANS_STATE_PURCHASED)
        {
            dmLogError("Invalid transaction state (must be iap.TRANS_STATE_PURCHASED).");
            lua_pop(L, 1);
            return 0;
        }
    }
    lua_pop(L, 1);

    lua_getfield(L, -1, "receipt");
    if (!lua_isstring(L, -1)) {
        dmLogError("Transaction error. Invalid transaction data, does not contain 'receipt' key.");
        lua_pop(L, 1);
    }
    else
    {
        const char * receipt = lua_tostring(L, -1);
        lua_pop(L, 1);

        dmAndroid::ThreadAttacher threadAttacher;
        JNIEnv* env = threadAttacher.GetEnv();
        jstring receiptUTF = env->NewStringUTF(receipt);
        env->CallVoidMethod(g_IAP.m_IAP, g_IAP.m_AcknowledgeTransaction, receiptUTF, g_IAP.m_IAPJNI);
        env->DeleteLocalRef(receiptUTF);
    }

    return 0;
}

static int IAP_Restore(lua_State* L)
{
    DM_LUA_STACK_CHECK(L, 1);

    const bool google_play = g_IAP.m_ProviderId == PROVIDER_ID_GOOGLE;
    uint64_t request_id = 0;
    if (google_play && !lua_isnoneornil(L, 1))
    {
        luaL_checktype(L, 1, LUA_TFUNCTION);
        request_id = AddPendingRequest(L, 1);
        if (request_id == 0)
        {
            return DM_LUA_ERROR("iap.restore() could not register the callback. Call it from a live script instance.");
        }
    }

    dmAndroid::ThreadAttacher threadAttacher;
    JNIEnv* env = threadAttacher.GetEnv();
    if (google_play)
    {
        env->CallVoidMethod(g_IAP.m_IAP, g_IAP.m_Restore, g_IAP.m_IAPJNI, (jlong)request_id);
    }
    else
    {
        env->CallVoidMethod(g_IAP.m_IAP, g_IAP.m_Restore, g_IAP.m_IAPJNI);
    }

    lua_pushboolean(L, 1);
    return 1;
}

static int IAP_SetListener(lua_State* L)
{
    DM_LUA_STACK_CHECK(L, 0);

    IAP* iap = &g_IAP;

    bool had_previous = iap->m_Listener != 0;

    if (iap->m_Listener)
        dmScript::DestroyCallback(iap->m_Listener);

    iap->m_Listener = dmScript::CreateCallback(L, 1);

    // On first set listener, trigger process old ones.
    if (!had_previous) {
        dmAndroid::ThreadAttacher threadAttacher;
        JNIEnv* env = threadAttacher.GetEnv();
        env->CallVoidMethod(g_IAP.m_IAP, g_IAP.m_ProcessPendingConsumables, g_IAP.m_IAPJNI);
    }
    return 0;
}

static int IAP_GetProviderId(lua_State* L)
{
    DM_LUA_STACK_CHECK(L, 1);

    lua_pushinteger(L, g_IAP.m_ProviderId);
    return 1;
}

static int IAP_GetCountry(lua_State* L)
{
    DM_LUA_STACK_CHECK(L, 0);
    uint64_t request_id = AddPendingRequest(L, 1);
    if (request_id)
    {
        dmAndroid::ThreadAttacher threadAttacher;
        JNIEnv* env = threadAttacher.GetEnv();
        env->CallVoidMethod(g_IAP.m_IAP, g_IAP.m_GetCountry, g_IAP.m_IAPJNI, (jlong)request_id);
    }
    return 0;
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


static char* CopyString(JNIEnv* env, jstring string)
{
    const char* chars = string ? env->GetStringUTFChars(string, 0) : 0;
    if (!chars)
    {
        return 0;
    }
    char* copy = strdup(chars);
    env->ReleaseStringUTFChars(string, chars);
    return copy;
}

static void QueueResult(JNIEnv* env, EIAPCommand command, jint responseCode, jstring data, jlong requestId, jboolean hasBillingResult, jint billingCode, jstring billingMessage, jint transactionCount = 0)
{
    IAPCommand cmd;
    cmd.m_Command = command;
    cmd.m_RequestId = (uint64_t)requestId;
    cmd.m_ResponseCode = responseCode;
    cmd.m_TransactionCount = transactionCount;
    cmd.m_Data = CopyString(env, data);
    cmd.m_HasBillingResult = hasBillingResult == JNI_TRUE;
    if (cmd.m_HasBillingResult)
    {
        cmd.m_BillingCode = billingCode;
        cmd.m_BillingMessage = CopyString(env, billingMessage);
    }
    IAP_Queue_Push(&g_IAP.m_CommandQueue, &cmd);
}

#ifdef __cplusplus
extern "C" {
#endif


JNIEXPORT void JNICALL Java_com_defold_iap_IapJNI_nativeOnProductsResult(JNIEnv* env, jobject, jint responseCode, jstring productList, jlong requestId, jboolean hasBillingResult, jint billingCode, jstring billingMessage)
{
    QueueResult(env, IAP_PRODUCT_RESULT, responseCode, productList, requestId, hasBillingResult, billingCode, billingMessage);
}

JNIEXPORT void JNICALL Java_com_defold_iap_IapJNI_nativeOnCountryResult(JNIEnv* env, jobject, jint responseCode, jstring country, jlong requestId, jboolean hasBillingResult, jint billingCode, jstring billingMessage)
{
    QueueResult(env, IAP_COUNTRY_RESULT, responseCode, country, requestId, hasBillingResult, billingCode, billingMessage);
}

JNIEXPORT void JNICALL Java_com_defold_iap_IapJNI_nativeOnPurchaseResult(JNIEnv* env, jobject, jint responseCode, jstring purchaseData, jlong requestId, jboolean hasBillingResult, jint billingCode, jstring billingMessage)
{
    dmLogInfo("Java_com_defold_iap_IapJNI_nativeOnPurchaseResult %d", (int)responseCode);
    QueueResult(env, IAP_PURCHASE_RESULT, responseCode, purchaseData, requestId, hasBillingResult, billingCode, billingMessage);
}

JNIEXPORT void JNICALL Java_com_defold_iap_IapJNI_nativeOnRestoreResult(JNIEnv* env, jobject, jint responseCode, jint transactionCount, jlong requestId, jboolean hasBillingResult, jint billingCode, jstring billingMessage)
{
    QueueResult(env, IAP_RESTORE_RESULT, responseCode, 0, requestId, hasBillingResult, billingCode, billingMessage, transactionCount);
}

#ifdef __cplusplus
}
#endif

static ErrorReason BillingResponseToErrorReason(BillingResponse response)
{
    switch (response)
    {
    case BILLING_RESPONSE_RESULT_ITEM_ALREADY_OWNED:
        return REASON_ITEM_ALREADY_OWNED;
    case BILLING_RESPONSE_RESULT_USER_CANCELED:
        return REASON_USER_CANCELED;
    default:
        return REASON_UNSPECIFIED;
    }
}

static void PushBillingError(lua_State* L, const char* error, int reason, const IAPCommand* cmd)
{
    IAP_PushError(L, error, reason);
    if (cmd->m_HasBillingResult)
    {
        lua_pushinteger(L, cmd->m_BillingCode);
        lua_setfield(L, -2, "billing_code");
        lua_pushstring(L, cmd->m_BillingMessage ? cmd->m_BillingMessage : "");
        lua_setfield(L, -2, "billing_message");
    }
}

static uint32_t FindPendingRequestIndex(uint64_t request_id)
{
    for (uint32_t i = 0; i < g_IAP.m_PendingRequests.Size(); ++i)
    {
        if (g_IAP.m_PendingRequests[i].m_Id == request_id)
        {
            return i;
        }
    }
    return g_IAP.m_PendingRequests.Size();
}

static void PushRequestError(lua_State* L, const IAPCommand* cmd)
{
    const char* error = "failed to fetch product";
    if (cmd->m_Command == IAP_RESTORE_RESULT) {
        error = "failed to restore purchases";
    } else if (cmd->m_Command == IAP_COUNTRY_RESULT) {
        error = "failed to get store country";
    }

    dmLogError("IAP: %s (response %d)", error, cmd->m_ResponseCode);
    lua_pushnil(L);
    PushBillingError(L, error, BillingResponseToErrorReason((BillingResponse)cmd->m_ResponseCode), cmd);
}

static void PushRequestResult(lua_State* L, const IAPCommand* cmd, int32_t delivered_transactions)
{
    if (cmd->m_ResponseCode != BILLING_RESPONSE_RESULT_OK) {
        PushRequestError(L, cmd);
        return;
    }

    if (cmd->m_Command == IAP_RESTORE_RESULT) {
        if (delivered_transactions == cmd->m_TransactionCount) {
            lua_pushinteger(L, delivered_transactions);
            lua_pushnil(L);
        } else {
            lua_pushnil(L);
            IAP_PushError(L, "failed to deliver restored purchases to the purchase listener", REASON_UNSPECIFIED);
        }
        return;
    }

    const char* data = (const char*)cmd->m_Data;
    if (!data || !data[0]) {
        PushRequestError(L, cmd);
        return;
    }

    if (cmd->m_Command == IAP_COUNTRY_RESULT) {
        lua_pushstring(L, data);
    } else {
        dmScript::JsonToLua(L, data, strlen(data));
    }
    lua_pushnil(L);
}

static void HandleRequestResult(const IAPCommand* cmd)
{
    const uint32_t index = FindPendingRequestIndex(cmd->m_RequestId);
    if (index == g_IAP.m_PendingRequests.Size())
    {
        dmLogWarning("Received IAP result for an unknown or completed request");
        return;
    }

    const IAPPendingRequest request = g_IAP.m_PendingRequests[index];
    g_IAP.m_PendingRequests.EraseSwap(index);
    dmScript::LuaCallbackInfo* callback = request.m_Callback;
    lua_State* L = dmScript::GetCallbackLuaContext(callback);
    int top = lua_gettop(L);

    if (!dmScript::IsCallbackValid(callback) || !dmScript::SetupCallback(callback))
    {
        dmScript::DestroyCallback(callback);
        assert(top == lua_gettop(L));
        return;
    }

    PushRequestResult(L, cmd, request.m_DeliveredTransactions);
    dmScript::PCall(L, 3, 0);

    dmScript::TeardownCallback(callback);
    dmScript::DestroyCallback(callback);

    assert(top == lua_gettop(L));
}

static void HandlePurchaseResult(const IAPCommand* cmd)
{
    dmScript::LuaCallbackInfo* callback = g_IAP.m_Listener;
    if (callback == 0)
    {
        dmLogWarning("Received purchase result but no listener was set!");
        return;
    }

    lua_State* L = dmScript::GetCallbackLuaContext(callback);
    int top = lua_gettop(L);

    if (!dmScript::IsCallbackValid(callback) || !dmScript::SetupCallback(callback))
    {
        assert(top == lua_gettop(L));
        return;
    }

    const bool has_transaction = cmd->m_ResponseCode == BILLING_RESPONSE_RESULT_OK && cmd->m_Data != 0;
    if (has_transaction) {
        const char* json = (const char*)cmd->m_Data;
        dmScript::JsonToLua(L, json, strlen(json)); // throws lua error if it fails
        lua_pushnil(L);
    } else if (cmd->m_ResponseCode == BILLING_RESPONSE_RESULT_OK) {
        dmLogError("IAP error, purchase response was null");
        lua_pushnil(L);
        PushBillingError(L, "purchase response was null", REASON_UNSPECIFIED, cmd);
    } else if (cmd->m_ResponseCode == BILLING_RESPONSE_RESULT_USER_CANCELED) {
        lua_pushnil(L);
        PushBillingError(L, "user canceled purchase", REASON_USER_CANCELED, cmd);
    } else {
        dmLogError("IAP error %d", cmd->m_ResponseCode);
        lua_pushnil(L);
        PushBillingError(L, "failed to buy product", BillingResponseToErrorReason((BillingResponse)cmd->m_ResponseCode), cmd);
    }

    const int status = dmScript::PCall(L, 3, 0);
    dmScript::TeardownCallback(callback);

    if (cmd->m_RequestId && has_transaction && status == 0) {
        // The listener can start another restore, so look up the request after calling Lua.
        const uint32_t index = FindPendingRequestIndex(cmd->m_RequestId);
        if (index < g_IAP.m_PendingRequests.Size()) {
            ++g_IAP.m_PendingRequests[index].m_DeliveredTransactions;
        }
    }

    assert(top == lua_gettop(L));
}

static dmExtension::Result InitializeIAP(dmExtension::Params* params)
{
    IAP_Queue_Create(&g_IAP.m_CommandQueue);

    g_IAP.m_autoFinishTransactions = dmConfigFile::GetInt(params->m_ConfigFile, "iap.auto_finish_transactions", 1) == 1;

    dmAndroid::ThreadAttacher threadAttacher;
    JNIEnv* env = threadAttacher.GetEnv();

    const char* provider = dmConfigFile::GetString(params->m_ConfigFile, "android.iap_provider", "GooglePlay");
    const char* class_name = "com.defold.iap.IapGooglePlay";
    const char* restore_signature = "(Lcom/defold/iap/IRestoreListener;J)V";

    g_IAP.m_ProviderId = PROVIDER_ID_GOOGLE;
    if (!strcmp(provider, "Amazon")) {
        g_IAP.m_ProviderId = PROVIDER_ID_AMAZON;
        class_name = "com.defold.iap.IapAmazon";
        restore_signature = "(Lcom/defold/iap/IPurchaseListener;)V";
    }
    else if (strcmp(provider, "GooglePlay")) {
        dmLogWarning("Unknown IAP provider name [%s], defaulting to GooglePlay", provider);
    }

    jclass iap_class = dmAndroid::LoadClass(env, class_name);
    jclass iap_jni_class = dmAndroid::LoadClass(env, "com.defold.iap.IapJNI");

    g_IAP.m_Invalidate = env->GetMethodID(iap_jni_class, "invalidate", "()V");

    g_IAP.m_List = env->GetMethodID(iap_class, "listItems", "(Ljava/lang/String;Lcom/defold/iap/IListProductsListener;J)V");
    g_IAP.m_GetCountry = env->GetMethodID(iap_class, "getCountry", "(Lcom/defold/iap/ICountryListener;J)V");
    g_IAP.m_Buy = env->GetMethodID(iap_class, "buy", "(Ljava/lang/String;Ljava/lang/String;Lcom/defold/iap/IPurchaseListener;)V");
    g_IAP.m_Restore = env->GetMethodID(iap_class, "restore", restore_signature);
    g_IAP.m_Stop = env->GetMethodID(iap_class, "stop", "()V");
    g_IAP.m_ProcessPendingConsumables = env->GetMethodID(iap_class, "processPendingConsumables", "(Lcom/defold/iap/IPurchaseListener;)V");
    g_IAP.m_FinishTransaction = env->GetMethodID(iap_class, "finishTransaction", "(Ljava/lang/String;Lcom/defold/iap/IPurchaseListener;)V");
    g_IAP.m_AcknowledgeTransaction = env->GetMethodID(iap_class, "acknowledgeTransaction", "(Ljava/lang/String;Lcom/defold/iap/IPurchaseListener;)V");

    jmethodID jni_constructor = env->GetMethodID(iap_class, "<init>", "(Landroid/app/Activity;Z)V");
    g_IAP.m_IAP = env->NewGlobalRef(env->NewObject(iap_class, jni_constructor, threadAttacher.GetActivity()->clazz, g_IAP.m_autoFinishTransactions));

    jni_constructor = env->GetMethodID(iap_jni_class, "<init>", "()V");
    g_IAP.m_IAPJNI = env->NewGlobalRef(env->NewObject(iap_jni_class, jni_constructor));

    lua_State*L = params->m_L;
    int top = lua_gettop(L);
    luaL_register(L, LIB_NAME, IAP_methods);

    IAP_PushConstants(L);

    lua_pop(L, 1);
    assert(top == lua_gettop(L));

    return dmExtension::RESULT_OK;
}

static void FreeCommandData(IAPCommand* cmd)
{
    free(cmd->m_Data);
    free(cmd->m_BillingMessage);
}

static void IAP_OnCommand(IAPCommand* cmd, void*)
{
    switch (cmd->m_Command)
    {
    case IAP_PRODUCT_RESULT:
    case IAP_COUNTRY_RESULT:
    case IAP_RESTORE_RESULT:
        HandleRequestResult(cmd);
        break;
    case IAP_PURCHASE_RESULT:
        HandlePurchaseResult(cmd);
        break;

    default:
        assert(false);
    }

    FreeCommandData(cmd);
}

static dmExtension::Result UpdateIAP(dmExtension::Params* params)
{
    IAP_Queue_Flush(&g_IAP.m_CommandQueue, IAP_OnCommand, 0);
    return dmExtension::RESULT_OK;
}

static dmExtension::Result FinalizeIAP(dmExtension::Params* params)
{
    dmAndroid::ThreadAttacher threadAttacher;
    JNIEnv* env = threadAttacher.GetEnv();

    // Do not hold the queue mutex while waiting for a Java callback to finish.
    // Old Java listeners remain invalid even if the engine initializes again.
    env->CallVoidMethod(g_IAP.m_IAPJNI, g_IAP.m_Invalidate);
    env->CallVoidMethod(g_IAP.m_IAP, g_IAP.m_Stop);

    for (uint32_t i = 0; i < g_IAP.m_PendingRequests.Size(); ++i)
        dmScript::DestroyCallback(g_IAP.m_PendingRequests[i].m_Callback);
    g_IAP.m_PendingRequests.SetCapacity(0);

    // Producers are stopped. Discard responses without invoking Lua during finalization.
    for (uint32_t i = 0; i < g_IAP.m_CommandQueue.m_Commands.Size(); ++i)
        FreeCommandData(&g_IAP.m_CommandQueue.m_Commands[i]);
    g_IAP.m_CommandQueue.m_Commands.SetCapacity(0);
    IAP_Queue_Destroy(&g_IAP.m_CommandQueue);

    if (g_IAP.m_Listener && params->m_L == dmScript::GetCallbackLuaContext(g_IAP.m_Listener)) {
        dmScript::DestroyCallback(g_IAP.m_Listener);
        g_IAP.m_Listener = 0;
    }

    env->DeleteGlobalRef(g_IAP.m_IAP);
    env->DeleteGlobalRef(g_IAP.m_IAPJNI);
    g_IAP.m_IAP = NULL;
    g_IAP.m_IAPJNI = NULL;
    return dmExtension::RESULT_OK;
}

DM_DECLARE_EXTENSION(IAPExt, "IAP", 0, 0, InitializeIAP, UpdateIAP, 0, FinalizeIAP)

#endif //DM_PLATFORM_ANDROID
