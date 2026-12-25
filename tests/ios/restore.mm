// Exercise the real iOS observer, command queues and Defold Lua callbacks on macOS.
// Only the StoreKit payment queue and its transactions are simulated.
#include <script/script.h>
#import <StoreKit/StoreKit.h>

@interface TestQueue : NSObject
@property (assign) id<SKPaymentTransactionObserver> observer;
@property (assign) NSArray* transactions;
@property (assign) SKPaymentTransaction* lastFinished;
@property int starts;
@property int finishes;
@end

@implementation TestQueue
- (void)addTransactionObserver:(id<SKPaymentTransactionObserver>)observer {
    assert(!self.observer);
    self.observer = observer;
}
- (void)removeTransactionObserver:(id<SKPaymentTransactionObserver>)observer {
    assert(self.observer == observer);
    self.observer = nil;
}
- (void)restoreCompletedTransactions { ++self.starts; }
- (void)finishTransaction:(SKPaymentTransaction*)transaction {
    self.lastFinished = transaction;
    ++self.finishes;
}
@end

static TestQueue* store;
@implementation SKPaymentQueue (IAPTest)
+ (SKPaymentQueue*)testQueue { return (SKPaymentQueue*)store; }
@end

#define defaultQueue testQueue
#include "../../extension-iap/src/iap_ios.mm"
#undef defaultQueue

@interface TestTransaction : NSObject
@property (assign) NSString* productIdentifier;
@property (assign) NSString* transactionIdentifier;
@property SKPaymentTransactionState transactionState;
@property (assign) TestTransaction* originalTransaction;
@end

@implementation TestTransaction
- (id)payment { return self; }
- (NSDate*)transactionDate { return nil; }
@end

static TestTransaction* Transaction(NSString* product, SKPaymentTransactionState state = SKPaymentTransactionStateRestored)
{
    static unsigned nextId;
    TestTransaction* t = [[[TestTransaction alloc] init] autorelease];
    t.productIdentifier = product;
    t.transactionIdentifier = [NSString stringWithFormat:@"tx%u", ++nextId];
    t.transactionState = state;
    if (state == SKPaymentTransactionStateRestored) {
        t.originalTransaction = Transaction(product, SKPaymentTransactionStatePurchased);
    }
    return t;
}

#include "../restore_context.h"

static void Notify(NSArray* transactions) {
    [store.observer paymentQueue:(SKPaymentQueue*)store updatedTransactions:transactions];
}

static void Complete() {
    [store.observer paymentQueueRestoreCompletedTransactionsFinished:(SKPaymentQueue*)store];
}

static void Fail(SKErrorCode code) {
    NSError* error = [NSError errorWithDomain:SKErrorDomain code:code userInfo:nil];
    [store.observer paymentQueue:(SKPaymentQueue*)store restoreCompletedTransactionsFailedWithError:error];
}

static void TestRestore()
{
    Instance *ui, *player;
    PrepareRestore(ui, player);
    assert(store.starts == 0);

    // Missing listener with a real purchase must never look like an empty restore.
    Lua("assert(iap.restore(done) == true)");
    Notify(@[Transaction(@"vip")]);
    Complete();
    Update();
    Lua("expect('error')");
    assert(store.finishes == 0);

    Use("player");
    Lua("iap.set_listener(listener)");
    Use("ui");
    // Ignore unrelated events and explicit scans when counting this request.
    Notify(@[Transaction(@"before")]);
    store.transactions = @[Transaction(@"pending")];
    Lua("assert(iap.restore(done))");
    Lua("iap.process_pending_transactions()");
    store.transactions = nil;
    Notify(@[Transaction(@"new", SKPaymentTransactionStatePurchased), Transaction(@"vip")]);
    Update();
    Lua("expect('before,pending,new,vip')");
    Notify(@[Transaction(@"other")]);
    Complete();
    Complete();
    Lua("expect('')");
    Update();
    Lua("expect('other,ok2')");
    assert(store.finishes == 4); // Manual fulfillment leaves the new purchase pending.

    // The observer need not have seen an existing queue entry before the restore.
    store.transactions = @[Transaction(@"previous")];
    Lua("iap.restore(done)");
    Notify(store.transactions);
    Complete();
    Update();
    Lua("expect('ok0')");
    assert(store.finishes == 4);
    store.transactions = nil;

    // Without an ID an update cannot be attributed safely to this request.
    TestTransaction* unidentified = Transaction(@"vip");
    unidentified.transactionIdentifier = nil;
    Lua("iap.restore(done)");
    Notify(@[unidentified]);
    Complete();
    Update();
    Lua("expect('error')");
    assert(store.finishes == 4);

    // Serialize legacy, callback, and explicit nil requests, including same-frame results.
    const int starts = store.starts;
    Lua("assert(iap.restore() == true and iap.restore(done) and iap.restore(nil) and iap.restore(done))");
    assert(store.starts == starts + 1);
    Notify(@[Transaction(@"legacy")]);
    Complete();
    Update();
    assert(store.starts == starts + 2);
    Complete();
    Update();
    assert(store.starts == starts + 3);
    Fail(SKErrorUnknown);
    Update();
    assert(store.starts == starts + 4);
    Notify(@[Transaction(@"partial")]);
    Fail(SKErrorUnknown);
    Update();
    Lua("expect('legacy,ok0,partial,error')");

    Lua("iap.restore(function(...) done(...) assert(iap.restore(done)) end)");
    Fail(SKErrorPaymentCancelled);
    Update();
    Lua("expect('cancel')");
    Complete();
    Update();
    Lua("expect('ok0')");

    // A listener can request another restore before the first result is dispatched.
    Lua(R"(
        iap.set_listener(function(self, transaction)
            record(transaction.ident)
            assert(iap.restore(done))
        end)
        iap.restore(done)
    )");
    Notify(@[Transaction(@"retry")]);
    Complete();
    Update();
    Lua("expect('retry,ok1')");
    Complete();
    Update();
    Lua("expect('ok0')");

    Use("player");
    Lua("iap.set_listener(listener)");
    Use("ui");
    player->valid = false;
    Lua("iap.restore(done)");
    Notify(@[Transaction(@"vip")]);
    Complete();
    Update();
    Lua("expect('error')");
    player->valid = true;

    // Replacement before and during delivery, plus a Lua error after partial delivery.
    Lua("iap.restore(done)");
    Notify(@[Transaction(@"one"), Transaction(@"two")]);
    Complete();
    Use("player");
    Lua("iap.set_listener(function() record('replaced') iap.set_listener(listener) error('expected listener error') end)");
    Update();
    Lua("expect('replaced,two,error')");

    // A dead completion owner cannot be called and must release its slot.
    Use("ui");
    Lua("iap.restore(done)");
    ui->valid = false;
    Complete();
    Update();
    ui->valid = true;
    Lua("expect('') iap.restore(done)");
    Complete();
    Update();
    Lua("expect('ok0')");

    // Drop the instance context entirely while another request is waiting.
    Instance* deleted = NewInstance("deleted");
    Use("deleted");
    Lua("iap.restore(function() record('stale') end)");
    Use("ui");
    luaL_unref(params.m_L, LUA_REGISTRYINDEX, deleted->ref);
    deleted->ref = LUA_NOREF;
    deleted->valid = false;
    Lua("deleted = nil collectgarbage() iap.restore(done)");
    Complete();
    Update();
    Complete();
    Update();
    Lua("expect('ok0')");
}

static void TestEarlyPendingScan()
{
    Instance *ui, *player;
    PrepareRestore(ui, player);
    Use("player");
    Lua("iap.set_listener(listener)");
    Use("ui");

    // The queue can show a fresh restore before updatedTransactions arrives.
    // A scan may deliver the older entry, but must leave VIP for the observer.
    const int finishes = store.finishes;
    TestTransaction* older = Transaction(@"older");
    store.transactions = @[older];
    Lua("iap.restore(done)");
    TestTransaction* fresh = Transaction(@"vip");
    store.transactions = @[older, fresh];
    Lua("iap.process_pending_transactions()");
    Update();
    Lua("expect('older')");
    assert(store.finishes == finishes + 1 && store.lastFinished == (SKPaymentTransaction*)older);
    Notify(store.transactions);
    Complete();
    Update();
    Lua("expect('vip,ok1')");
    assert(store.finishes == finishes + 2 && store.lastFinished == (SKPaymentTransaction*)fresh);
    [store.observer paymentQueue:(SKPaymentQueue*)store removedTransactions:store.transactions];
    store.transactions = nil;

    // An early scan must not turn a delivery failure into an empty success.
    player->valid = false;
    Lua("iap.restore(done)");
    store.transactions = @[Transaction(@"vip")];
    Lua("iap.process_pending_transactions()");
    Update();
    assert(store.finishes == finishes + 2);
    Notify(store.transactions);
    Complete();
    Update();
    Lua("expect('error')");
    player->valid = true;
    [store.observer paymentQueue:(SKPaymentQueue*)store removedTransactions:store.transactions];
    store.transactions = nil;
}

static void TestPendingScanFromRestoreCallback()
{
    Instance *ui, *player;
    PrepareRestore(ui, player);
    Use("player");
    Lua(R"(
        iap.set_listener(function(self, transaction, err)
            assert(self == player and not err)
            record(transaction.trans_ident)
        end)
    )");
    Use("ui");

    const int finishes = store.finishes;
    TestTransaction* pending = Transaction(@"vip");
    pending.transactionIdentifier = @"older";
    store.transactions = @[pending];
    Lua(R"(
        assert(iap.restore(function(...)
            done(...)
            iap.process_pending_transactions()
        end))
    )");

    // Both entries are still in StoreKit's queue when the callback scans it.
    TestTransaction* fresh = Transaction(@"vip");
    fresh.transactionIdentifier = @"current";
    fresh.originalTransaction = pending.originalTransaction;
    store.transactions = @[pending, fresh];
    Notify(store.transactions);
    assert(store.finishes == finishes + 1 && store.lastFinished == (SKPaymentTransaction*)fresh);
    Complete();
    Update();
    Lua("expect('current,ok1')");
    Update();
    Lua("expect('older')");
    assert(store.finishes == finishes + 2 && store.lastFinished == (SKPaymentTransaction*)pending);

    // StoreKit can supply a new object for the same ID before confirming removal.
    TestTransaction* replay = Transaction(@"vip");
    replay.transactionIdentifier = fresh.transactionIdentifier;
    replay.originalTransaction = pending.originalTransaction;
    store.transactions = @[pending, replay];
    Lua("iap.process_pending_transactions()");
    Notify(store.transactions);
    Update();
    Lua("expect('')");
    assert(store.finishes == finishes + 2);
    [store.observer paymentQueue:(SKPaymentQueue*)store removedTransactions:store.transactions];
    store.transactions = nil;
}

static void FinalizeApp(ExtensionAppExitCode status)
{
    dmExtension::AppParams app = {};
    app.m_ExitStatus = status;
    AppFinalizeIAP(&app);
    if (status == EXTENSION_APP_EXIT_CODE_EXIT)
        assert(!store.observer && !g_IAP.m_Observer);
}

static void EndSession(ExtensionAppExitCode status)
{
    FinalizeIAP(&params);
    FinalizeApp(status);
    assert(!g_IAP.m_RestoreRequests.FirstId() && g_IAP.m_ObservableQueue.m_Commands.Empty());
}

static void TestRebootBeforeRemoval()
{
    Instance *ui, *player;
    PrepareRestore(ui, player);
    Use("player");
    Lua("iap.set_listener(listener)");
    Use("ui");
    const int finishes = store.finishes;
    Lua("iap.restore(done)");
    store.transactions = @[Transaction(@"vip")];
    Notify(store.transactions);
    Complete();
    Update();
    Lua("expect('vip,ok1')");
    assert(store.finishes == finishes + 1);

    // StoreKit still lists the finished ID. Its removal must not block a new
    // restore or allow a scan from the new callback to deliver it again.
    EndSession(EXTENSION_APP_EXIT_CODE_REBOOT);
    InitializeIAP(&params);
    Use("player");
    Lua("iap.set_listener(listener)");
    Use("ui");
    const int starts = store.starts;
    Lua("iap.restore(function(...) done(...) iap.process_pending_transactions() end)");
    assert(store.starts == starts + 1);
    Notify(store.transactions);
    Complete();
    Update();
    Update();
    Lua("expect('ok0')");
    assert(store.finishes == finishes + 1);

    [store.observer paymentQueue:(SKPaymentQueue*)store removedTransactions:store.transactions];
    store.transactions = nil;
    EndSession(EXTENSION_APP_EXIT_CODE_REBOOT);
    assert(!store.observer);
    InitializeIAP(&params);
}

static void TestStoreKitReboot()
{
    Instance *ui, *player;
    PrepareRestore(ui, player);
    Use("player");
    Lua("iap.set_listener(listener)");
    Use("ui");

    // A terminal notification already in the engine queue needs no further waiting.
    Lua(R"(
        local function abandoned() record("stale") end
        weak = setmetatable({abandoned}, {__mode = "v"})
        iap.restore(abandoned)
        iap.restore(abandoned)
    )");
    NSArray* discarded = @[Transaction(@"discard")];
    Notify(discarded);
    [store.observer paymentQueue:(SKPaymentQueue*)store removedTransactions:discarded];
    Complete();
    id<SKPaymentTransactionObserver> old = [store.observer retain];
    EndSession(EXTENSION_APP_EXIT_CODE_REBOOT);
    assert(!store.observer);
    Lua("collectgarbage() assert(weak[1] == nil) expect('')");

    InitializeIAP(&params);
    Use("player");
    Lua("iap.set_listener(listener)");
    Use("ui");
    Lua(R"(
        local function abandoned() record("stale") end
        weak = setmetatable({abandoned}, {__mode = "v"})
        iap.restore(abandoned)
    )");
    [old paymentQueue:(SKPaymentQueue*)store updatedTransactions:@[(SKPaymentTransaction*)Transaction(@"late")]];
    [old paymentQueueRestoreCompletedTransactionsFinished:(SKPaymentQueue*)store];
    [old release];
    Notify(@[Transaction(@"inflight")]);
    Update();
    Lua("expect('inflight')");

    // Reboot before StoreKit finishes. Its next completion goes to the currently
    // registered observer and must not report an empty result for the new request.
    int starts = store.starts;
    EndSession(EXTENSION_APP_EXIT_CODE_REBOOT);
    assert(store.observer);
    Lua("collectgarbage() assert(weak[1] == nil)");
    InitializeIAP(&params);
    Use("player");
    Lua("iap.set_listener(listener)");
    Use("ui");
    Lua("assert(iap.restore(done))");
    assert(store.starts == starts);
    const int finishes = store.finishes;
    TestTransaction* pending = Transaction(@"vip");
    store.transactions = @[pending];
    Notify(@[pending, Transaction(@"new", SKPaymentTransactionStatePurchased)]);
    Update();
    Lua("expect('new')");
    assert(store.finishes == finishes);
    Complete();
    Notify(@[pending]); // Old completion queued, new restore still waiting for Update().
    Update();
    Lua("expect('')");
    assert(store.starts == starts + 1);

    // On foregrounding, StoreKit can replay the old transaction in a new
    // object. It must not reach the listener as part of this empty restore.
    TestTransaction* replay = Transaction(@"vip");
    replay.transactionIdentifier = pending.transactionIdentifier;
    replay.originalTransaction = pending.originalTransaction;
    Notify(@[replay]);
    Complete();
    Update();
    Lua("expect('ok0')");
    assert(store.finishes == finishes);

    // A real restore of the same original purchase has a new transaction ID.
    Lua("assert(iap.restore(done))");
    TestTransaction* fresh = Transaction(@"vip");
    fresh.originalTransaction = pending.originalTransaction;
    Notify(@[replay, fresh]);
    Notify(@[fresh]); // Repeated before StoreKit confirms removal.
    Complete();
    Update();
    Lua("expect('vip,ok1')");
    assert(store.finishes == finishes + 1 && store.lastFinished == (SKPaymentTransaction*)fresh);
    [store.observer paymentQueue:(SKPaymentQueue*)store removedTransactions:@[(SKPaymentTransaction*)fresh]];

    // The undelivered transaction remains available to an explicit scan.
    Lua("iap.process_pending_transactions()");
    Update();
    Lua("expect('vip')");
    assert(store.finishes == finishes + 2 && store.lastFinished == (SKPaymentTransaction*)pending);
    [store.observer paymentQueue:(SKPaymentQueue*)store removedTransactions:store.transactions];
    store.transactions = nil;

    // A callback-free restore can outlive multiple Lua sessions. Its cancellation
    // releases the queue exactly once, without canceling the new restore.
    Lua("iap.restore()");
    starts = store.starts;
    EndSession(EXTENSION_APP_EXIT_CODE_REBOOT);
    InitializeIAP(&params);
    Lua("iap.restore(done)");
    EndSession(EXTENSION_APP_EXIT_CODE_REBOOT);
    InitializeIAP(&params);
    Lua("iap.restore(done)");
    assert(store.starts == starts);
    Fail(SKErrorPaymentCancelled);
    Update();
    Lua("expect('')");
    assert(store.starts == starts + 1);
    Complete();
    Update();
    Lua("expect('ok0')");

    // StoreKit may finish between sessions, when no command queue exists.
    Lua("iap.restore(done)");
    starts = store.starts;
    EndSession(EXTENSION_APP_EXIT_CODE_REBOOT);
    Notify(@[Transaction(@"late")]);
    Fail(SKErrorUnknown);
    InitializeIAP(&params);
    Lua("iap.restore(done)");
    assert(store.starts == starts + 1);
    Complete();
    Update();
    Lua("expect('ok0')");

    Lua("iap.restore(done)");
    EndSession(EXTENSION_APP_EXIT_CODE_EXIT);
    InitializeIAP(&params);
}

static void RunIOSTest(void (*test)())
{
    RunTest("[iap]\nauto_finish_transactions=0\n", test);
    // RunTest finalizes the Lua session. A full app exit also releases any
    // observer waiting for StoreKit to acknowledge finished transactions.
    FinalizeApp(EXTENSION_APP_EXIT_CODE_EXIT);
}

int main()
{
    @autoreleasepool {
        store = [[TestQueue alloc] init];
        RunIOSTest(TestRestore);
        RunIOSTest(TestEarlyPendingScan);
        RunIOSTest(TestPendingScanFromRestoreCallback);
        RunIOSTest(TestRebootBeforeRemoval);
        RunIOSTest(TestStoreKitReboot);
        [store release];
        puts("PASS: iOS restore");
    }
}
