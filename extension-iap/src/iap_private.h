#if defined(DM_PLATFORM_HTML5) || defined(DM_PLATFORM_ANDROID) || defined(DM_PLATFORM_IOS)

#ifndef IAP_PRIVATE_H
#define IAP_PRIVATE_H

#include <dmsdk/sdk.h>

enum EIAPCommand
{
    IAP_PRODUCT_RESULT,
    IAP_PURCHASE_RESULT,
    IAP_COUNTRY_RESULT,
    IAP_RESTORE_RESULT,
};

struct DM_ALIGNED(16) IAPCommand
{
    IAPCommand()
    {
        memset(this, 0, sizeof(IAPCommand));
    }

    // Used for storing eventual callback info (if needed)
    dmScript::LuaCallbackInfo* m_Callback;

    // One-shot requests are resolved to Lua callbacks on the engine thread.
    uint64_t m_RequestId;

    // The actual command payload
    int32_t  	m_Command;
    int32_t  	m_ResponseCode;
    void*    	m_Data;
    int32_t     m_TransactionCount;

    // Optional raw Google Play diagnostics, separate from the mapped response code.
    bool        m_HasBillingResult;
    int32_t     m_BillingCode;
    char*       m_BillingMessage;
};

struct IAPCommandQueue
{
    dmArray<IAPCommand>  m_Commands;
    dmMutex::HMutex      m_Mutex;
};

struct IAPPendingRequest
{
    uint64_t                   m_Id;
    dmScript::LuaCallbackInfo* m_Callback;
    int32_t                    m_DeliveredTransactions;
};

// Engine thread only. Store callbacks pass IDs through IAPCommand and never touch Lua.
struct IAPRequests
{
    IAPRequests() : m_NextId(0) {}

    // IDs start at one. StoreKit also queues restores with a null callback.
    uint64_t Add(dmScript::LuaCallbackInfo* callback);
    uint64_t FirstId() const;
    bool Take(uint64_t id, IAPPendingRequest* request);
    void RecordDelivery(uint64_t id);
    // Returns true if the request was pending, including failed or canceled restores.
    bool FinishRestore(const IAPCommand* cmd);
    void Clear();

private:
    uint32_t Find(uint64_t id) const;
    dmArray<IAPPendingRequest> m_Pending;
    uint64_t                   m_NextId;
};

char* IAP_List_CreateBuffer(lua_State* L);
void IAP_PushError(lua_State* L, const char* error, int reason);
void IAP_PushBillingError(lua_State* L, const char* error, const IAPCommand* cmd);
void IAP_PushConstants(lua_State* L, bool restore_callback_supported = false);
dmScript::LuaCallbackInfo* IAP_CreateRestoreCallback(lua_State* L);
void IAP_FinishCountryRequest(dmScript::LuaCallbackInfo* callback, const char* country, const char* unavailable_error);

typedef void (*IAPCommandFn)(IAPCommand* cmd, void* ctx);

void IAP_Queue_Create(IAPCommandQueue* queue);
void IAP_Queue_Destroy(IAPCommandQueue* queue);
// The command is copied by value into the queue
void IAP_Queue_Push(IAPCommandQueue* queue, IAPCommand* cmd);
void IAP_Queue_Flush(IAPCommandQueue* queue, IAPCommandFn fn, void* ctx);

#endif

#endif // DM_PLATFORM_HTML5 || DM_PLATFORM_ANDROID || DM_PLATFORM_IOS
