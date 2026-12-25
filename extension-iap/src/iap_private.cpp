#if defined(DM_PLATFORM_HTML5) || defined(DM_PLATFORM_ANDROID) || defined(DM_PLATFORM_IOS)

#include <dmsdk/sdk.h>

#include "iap.h"
#include "iap_private.h"
#include <string.h>
#include <stdlib.h>

// Creates a comma separated string, given a table where all values are strings (or numbers)
// Returns a malloc'ed string, which the caller must free
char* IAP_List_CreateBuffer(lua_State* L)
{
    int top = lua_gettop(L);

    luaL_checktype(L, 1, LUA_TTABLE);
    lua_pushnil(L);
    int length = 0;
    while (lua_next(L, 1) != 0) {
        if (length > 0) {
            ++length;
        }
        const char* p = lua_tostring(L, -1);
        if(!p)
        {
            luaL_error(L, "IAP: Failed to get value (string) from table");
        }
        length += strlen(p);
        lua_pop(L, 1);
    }

    char* buf = (char*)malloc(length+1);
    if( buf == 0 )
    {
        dmLogError("Could not allocate buffer of size %d", length+1);
        assert(top == lua_gettop(L));
        return 0;
    }
    buf[0] = '\0';

    int i = 0;
    lua_pushnil(L);
    while (lua_next(L, 1) != 0) {
        if (i > 0) {
            dmStrlCat(buf, ",", length+1);
        }
        const char* p = lua_tostring(L, -1);
        if(!p)
        {
            luaL_error(L, "IAP: Failed to get value (string) from table");
        }
        dmStrlCat(buf, p, length+1);
        lua_pop(L, 1);
        ++i;
    }

    assert(top == lua_gettop(L));
    return buf;
}

void IAP_PushError(lua_State* L, const char* error, int reason)
{
    if (error != 0) {
        lua_newtable(L);
        lua_pushstring(L, "error");
        lua_pushstring(L, error);
        lua_rawset(L, -3);
        lua_pushstring(L, "reason");
        lua_pushnumber(L, reason);
        lua_rawset(L, -3);
    } else {
        lua_pushnil(L);
    }
}

void IAP_PushBillingError(lua_State* L, const char* error, const IAPCommand* cmd)
{
    ErrorReason reason = REASON_UNSPECIFIED;
    if (cmd->m_ResponseCode == BILLING_RESPONSE_RESULT_USER_CANCELED)
        reason = REASON_USER_CANCELED;
    else if (cmd->m_ResponseCode == BILLING_RESPONSE_RESULT_ITEM_ALREADY_OWNED)
        reason = REASON_ITEM_ALREADY_OWNED;

    IAP_PushError(L, error, reason);
    if (cmd->m_HasBillingResult)
    {
        lua_pushinteger(L, cmd->m_BillingCode);
        lua_setfield(L, -2, "billing_code");
        lua_pushstring(L, cmd->m_BillingMessage ? cmd->m_BillingMessage : "");
        lua_setfield(L, -2, "billing_message");
    }
}

void IAP_PushConstants(lua_State* L, bool restore_callback_supported)
{
    #define SETCONSTANT(name) \
            lua_pushnumber(L, (lua_Number) name); \
            lua_setfield(L, -2, #name);\

        SETCONSTANT(TRANS_STATE_PURCHASING)
        SETCONSTANT(TRANS_STATE_PURCHASED)
        SETCONSTANT(TRANS_STATE_FAILED)
        SETCONSTANT(TRANS_STATE_RESTORED)
        SETCONSTANT(TRANS_STATE_UNVERIFIED)

        SETCONSTANT(REASON_UNSPECIFIED)
        SETCONSTANT(REASON_USER_CANCELED)
        SETCONSTANT(REASON_ITEM_ALREADY_OWNED)

        SETCONSTANT(PROVIDER_ID_GOOGLE)
        SETCONSTANT(PROVIDER_ID_AMAZON)
        SETCONSTANT(PROVIDER_ID_APPLE)
        SETCONSTANT(PROVIDER_ID_FACEBOOK)

    #undef SETCONSTANT

    if (restore_callback_supported)
    {
        lua_pushboolean(L, 1);
        lua_setfield(L, -2, "RESTORE_CALLBACK_SUPPORTED");
    }
}

dmScript::LuaCallbackInfo* IAP_CreateRestoreCallback(lua_State* L)
{
    DM_LUA_STACK_CHECK(L, 0);
    if (lua_isnoneornil(L, 1))
        return 0;

    luaL_checktype(L, 1, LUA_TFUNCTION);
    dmScript::LuaCallbackInfo* callback = dmScript::IsInstanceValid(L) ? dmScript::CreateCallback(L, 1) : 0;
    if (!callback)
    {
        DM_LUA_ERROR("iap.restore() could not register the callback. Call it from a live script instance.");
    }
    return callback;
}

uint64_t IAPRequests::Add(dmScript::LuaCallbackInfo* callback)
{
    if (m_Pending.Full())
        m_Pending.OffsetCapacity(4);
    IAPPendingRequest request = { ++m_NextId, callback, 0 };
    m_Pending.Push(request);
    return request.m_Id;
}

uint64_t IAPRequests::FirstId() const
{
    return m_Pending.Empty() ? 0 : m_Pending[0].m_Id;
}

uint32_t IAPRequests::Find(uint64_t id) const
{
    for (uint32_t i = 0; i < m_Pending.Size(); ++i)
    {
        if (m_Pending[i].m_Id == id)
            return i;
    }
    return m_Pending.Size();
}

bool IAPRequests::Take(uint64_t id, IAPPendingRequest* request)
{
    const uint32_t index = Find(id);
    if (index == m_Pending.Size())
    {
        dmLogWarning("Received IAP result for an unknown or completed request");
        return false;
    }

    // Detach before entering Lua, preserving the order of queued StoreKit requests.
    *request = m_Pending[index];
    IAPPendingRequest* first = m_Pending.Begin() + index;
    memmove(first, first + 1, (m_Pending.Size() - index - 1) * sizeof(*first));
    m_Pending.Pop();
    return true;
}

void IAPRequests::RecordDelivery(uint64_t id)
{
    if (!id)
        return;
    // The listener can enqueue another restore and reallocate the array.
    const uint32_t index = Find(id);
    if (index < m_Pending.Size())
        ++m_Pending[index].m_DeliveredTransactions;
}

static void InvokeRestoreCallback(const IAPPendingRequest& request, const IAPCommand* cmd)
{
    dmScript::LuaCallbackInfo* callback = request.m_Callback;
    if (!dmScript::IsCallbackValid(callback))
        return;
    lua_State* L = dmScript::GetCallbackLuaContext(callback);
    DM_LUA_STACK_CHECK(L, 0);
    if (!dmScript::SetupCallback(callback))
        return;

    if (cmd->m_ResponseCode != BILLING_RESPONSE_RESULT_OK)
    {
        lua_pushnil(L);
        IAP_PushBillingError(L, "failed to restore purchases", cmd);
    }
    else if (request.m_DeliveredTransactions != cmd->m_TransactionCount)
    {
        lua_pushnil(L);
        IAP_PushError(L, "failed to deliver restored purchases to the purchase listener", REASON_UNSPECIFIED);
    }
    else
    {
        lua_pushinteger(L, request.m_DeliveredTransactions);
        lua_pushnil(L);
    }
    dmScript::PCall(L, 3, 0);
    dmScript::TeardownCallback(callback);
}

bool IAPRequests::FinishRestore(const IAPCommand* cmd)
{
    IAPPendingRequest request;
    if (!Take(cmd->m_RequestId, &request))
        return false;
    if (request.m_Callback)
    {
        InvokeRestoreCallback(request, cmd);
        dmScript::DestroyCallback(request.m_Callback);
    }
    return true;
}

void IAPRequests::Clear()
{
    for (uint32_t i = 0; i < m_Pending.Size(); ++i)
    {
        if (m_Pending[i].m_Callback)
            dmScript::DestroyCallback(m_Pending[i].m_Callback);
    }
    m_Pending.SetCapacity(0);
}

void IAP_FinishCountryRequest(dmScript::LuaCallbackInfo* callback, const char* country, const char* unavailable_error)
{
    lua_State* L = dmScript::GetCallbackLuaContext(callback);
    DM_LUA_STACK_CHECK(L, 0);
    if (dmScript::IsCallbackValid(callback) && dmScript::SetupCallback(callback))
    {
        if (country && country[0])
        {
            lua_pushstring(L, country);
            lua_pushnil(L);
        }
        else
        {
            lua_pushnil(L);
            IAP_PushError(L, unavailable_error, REASON_UNSPECIFIED);
        }
        dmScript::PCall(L, 3, 0);
        dmScript::TeardownCallback(callback);
    }
    dmScript::DestroyCallback(callback);
}


void IAP_Queue_Create(IAPCommandQueue* queue)
{
    queue->m_Mutex = dmMutex::New();
}

void IAP_Queue_Destroy(IAPCommandQueue* queue)
{
    dmMutex::Delete(queue->m_Mutex);
    queue->m_Mutex = 0;
}

void IAP_Queue_Push(IAPCommandQueue* queue, IAPCommand* cmd)
{
    DM_MUTEX_SCOPED_LOCK(queue->m_Mutex);

    if(queue->m_Commands.Full())
    {
        queue->m_Commands.OffsetCapacity(2);
    }
    queue->m_Commands.Push(*cmd);
}

void IAP_Queue_Flush(IAPCommandQueue* queue, IAPCommandFn fn, void* ctx)
{
    assert(fn != 0);

    dmArray<IAPCommand> tmp;
    {
        DM_MUTEX_SCOPED_LOCK(queue->m_Mutex);
        if (queue->m_Commands.Empty())
        {
            return;
        }
        tmp.Swap(queue->m_Commands);
    }

    for(uint32_t i = 0; i != tmp.Size(); ++i)
    {
        fn(&tmp[i], ctx);
    }
}

#endif // DM_PLATFORM_HTML5 || DM_PLATFORM_ANDROID || DM_PLATFORM_IOS
