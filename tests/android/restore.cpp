// Run the Android Lua bindings and JNI result handlers with a simulated Java store.
#include <script/script.h>
#include <dmsdk/sdk.h>

#define JNIEXPORT
#define JNICALL
#define JNI_TRUE 1
typedef int jint;
typedef int64_t jlong;
typedef bool jboolean;
typedef const char* jstring;
typedef const char* jmethodID;
typedef const char* jclass;

struct JNIEnv {
    const char* restoreSignature;
    int restores;
    int amazonRestores;
    jlong restoreId, countryId, listId;

    jmethodID GetMethodID(jclass, const char* name, const char* signature) {
        if (!strcmp(name, "restore")) restoreSignature = signature;
        return name;
    }
    void CallVoidMethod(jobject, jmethodID method, jobject, jlong id) {
        if (!strcmp(method, "restore")) {
            ++restores;
            restoreId = id;
        } else if (!strcmp(method, "getCountry")) {
            countryId = id;
        }
    }
    void CallVoidMethod(jobject, jmethodID method, jobject) {
        if (!strcmp(method, "restore")) ++amazonRestores;
    }
    void CallVoidMethod(jobject, jmethodID, jstring, jobject, jlong id) { listId = id; }
    void CallVoidMethod(jobject, jmethodID, ...) {}
    jobject NewObject(jclass, jmethodID, ...) { return this; }
    jobject NewGlobalRef(jobject object) { return object; }
    void DeleteGlobalRef(jobject) {}
    jstring NewStringUTF(const char* s) { return s; }
    const char* GetStringUTFChars(jstring s, void*) { return s; }
    void ReleaseStringUTFChars(jstring, const char*) {}
    void DeleteLocalRef(jstring) {}
};

static JNIEnv store;
namespace dmAndroid {
    struct ThreadAttacher {
        jobject clazz = 0;
        ThreadAttacher* GetActivity() { return this; }
        JNIEnv* GetEnv() { return &store; }
    };
    static jclass LoadClass(JNIEnv*, const char* name) { return name; }
}

#include "../../extension-iap/src/iap_android.cpp"
#include "../restore_context.h"

static void Purchase(jlong id)
{
    Java_com_defold_iap_IapJNI_nativeOnPurchaseResult(&store, 0, BILLING_RESPONSE_RESULT_OK,
        R"({"ident":"vip","state":1})", id, true, 0, "");
}

static void Complete(jlong id, int count, int response = BILLING_RESPONSE_RESULT_OK, int billing = 0)
{
    Java_com_defold_iap_IapJNI_nativeOnRestoreResult(&store, 0, response, count, id, true, billing, "details");
}

static void TestGooglePlay()
{
    Instance *ui, *player;
    PrepareRestore(ui, player);
    assert(!strcmp(store.restoreSignature, "(Lcom/defold/iap/IRestoreListener;J)V"));
    assert(store.restores == 0);
    Lua("assert(iap.restore() == true and iap.restore(nil) == true)");
    assert(store.restores == 2 && store.restoreId == 0 && !g_IAP.m_PendingRequests.FirstId());

    // Missing listener and successful billing must produce a delivery error.
    Lua("assert(iap.restore(function(...) local _, _, e = ... assert(e.billing_code == nil) done(...) end))");
    Purchase(store.restoreId);
    Complete(store.restoreId, 1);
    Update();
    Lua("expect('error')");

    // Interleave out-of-order results with unrelated purchases, product and country requests.
    Use("player");
    Lua("iap.set_listener(listener)");
    Use("ui");
    Lua("iap.restore(function(...) record('first') done(...) end)");
    const jlong first = store.restoreId;
    Lua(R"(
        iap.get_country(function(self, country, err) assert(not err) record(country) end)
        iap.list({"vip"}, function(self, products, err) assert(not err) record(products.vip.ident) end)
        iap.restore(function(...) record("second") done(...) end)
    )");
    const jlong second = store.restoreId;
    assert(first && second && first != second);
    Purchase(first);
    Purchase(0);
    Complete(second, 0);
    Complete(second, 0); // duplicate
    Java_com_defold_iap_IapJNI_nativeOnCountryResult(&store, 0, 0, "US", store.countryId, true, 0, "");
    Java_com_defold_iap_IapJNI_nativeOnProductsResult(&store, 0, 0, R"({"vip":{"ident":"product"}})", store.listId, true, 0, "");
    Complete(first, 1);
    Lua("expect('')");
    Update();
    Lua("expect('vip,vip,second,ok0,US,product,first,ok1')");

    // Store failures take precedence over a partially delivered restore.
    Lua(R"(
        iap.restore(function(self, count, err)
            assert(err.billing_code == 12 and err.billing_message == "details")
            done(self, count, err)
            iap.restore(done)
        end)
    )");
    Purchase(store.restoreId);
    Complete(store.restoreId, 2, BILLING_RESPONSE_RESULT_ERROR, 12);
    Update();
    Lua("expect('vip,error')");
    Complete(store.restoreId, 0, BILLING_RESPONSE_RESULT_USER_CANCELED, 1);
    Update();
    Lua("expect('cancel')");

    player->valid = false;
    Lua("iap.restore(done)");
    Purchase(store.restoreId);
    Complete(store.restoreId, 1);
    Update();
    Lua("expect('error')");
    player->valid = true;

    // The listener can replace itself and start another restore before returning.
    Lua(R"(
        iap.set_listener(function()
            record("retry")
            iap.set_listener(function() record("new") end)
            collectgarbage()
            assert(iap.restore(done))
        end)
        iap.restore(done)
    )");
    const jlong original = store.restoreId;
    Purchase(original);
    Complete(original, 1);
    Update();
    assert(store.restoreId != original);
    Purchase(store.restoreId);
    Complete(store.restoreId, 1);
    Update();
    Lua("expect('retry,ok1,new,ok1')");

    Lua("iap.set_listener(function() error('expected listener error') end) iap.restore(done)");
    Purchase(store.restoreId);
    Complete(store.restoreId, 1);
    Update();
    Lua("expect('error')");

    Lua("iap.restore(done)");
    ui->valid = false;
    Complete(store.restoreId, 0);
    Update();
    ui->valid = true;
    Lua("expect('')");
    assert(!g_IAP.m_PendingRequests.FirstId());

    Lua("local f = function() record('stale') end weak = setmetatable({f}, {__mode='v'}) iap.restore(f)");
    Complete(store.restoreId, 0);
    FinalizeIAP(&params);
    Lua("collectgarbage() assert(weak[1] == nil) expect('')");
    InitializeIAP(&params);
    Update();
    Lua("expect('')");
}

static void TestAmazon()
{
    assert(!strcmp(store.restoreSignature, "(Lcom/defold/iap/IPurchaseListener;)V"));
    Lua(R"(
        assert(iap.get_provider_id() == iap.PROVIDER_ID_AMAZON)
        assert(iap.RESTORE_CALLBACK_SUPPORTED == nil)
        assert(iap.restore() == true and iap.restore(function() end) == true)
    )");
    assert(store.amazonRestores == 2 && !g_IAP.m_PendingRequests.FirstId());
}

int main()
{
    RunTest("[android]\niap_provider=GooglePlay\n", TestGooglePlay);
    RunTest("[android]\niap_provider=Amazon\n", TestAmazon);
    puts("PASS: Google Play restore and Amazon compatibility");
}
