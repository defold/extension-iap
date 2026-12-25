// Exercise the real iOS observer, command queues and Defold Lua callbacks on macOS.
// Only the StoreKit payment queue and its transactions are simulated.
#include <script/script.h>
#import <StoreKit/StoreKit.h>

@interface TestQueue : NSObject
@property (assign) id<SKPaymentTransactionObserver> observer;
@property (assign) NSArray* transactions;
@property int starts;
@property int finishes;
@end

@implementation TestQueue
- (void)addTransactionObserver:(id<SKPaymentTransactionObserver>)observer { self.observer = observer; }
- (void)removeTransactionObserver:(id<SKPaymentTransactionObserver>)observer {
    assert(self.observer == observer);
    self.observer = nil;
}
- (void)restoreCompletedTransactions { ++self.starts; }
- (void)finishTransaction:(SKPaymentTransaction*)transaction { ++self.finishes; }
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
@property SKPaymentTransactionState transactionState;
@property (assign) TestTransaction* originalTransaction;
@end

@implementation TestTransaction
- (id)payment { return self; }
- (NSString*)transactionIdentifier { return @"tx"; }
- (NSDate*)transactionDate { return nil; }
@end

static TestTransaction* Transaction(NSString* product, SKPaymentTransactionState state = SKPaymentTransactionStateRestored)
{
    TestTransaction* t = [[[TestTransaction alloc] init] autorelease];
    t.productIdentifier = product;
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
    Lua("assert(iap.restore(done))");
    store.transactions = @[Transaction(@"pending")];
    Lua("iap.process_pending_transactions()");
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

    // Finalize with a queued purchase, terminal event and another restore waiting.
    Lua(R"(
        local function abandoned() record("stale") end
        weak = setmetatable({abandoned}, {__mode = "v"})
        iap.restore(abandoned)
        iap.restore(abandoned)
    )");
    Notify(@[Transaction(@"discard")]);
    Complete();
    FinalizeIAP(&params);
    assert(!store.observer && !g_IAP.m_RestoreRequests.FirstId() && g_IAP.m_ObservableQueue.m_Commands.Empty());
    Lua("collectgarbage() assert(weak[1] == nil) expect('')");

    // Reboot with a partial delivery and no terminal notification yet.
    InitializeIAP(&params);
    Use("player");
    Lua("iap.set_listener(listener)");
    Use("ui");
    Lua("iap.restore(done)");
    Notify(@[Transaction(@"inflight")]);
    Update();
    Lua("expect('inflight')");
    id<SKPaymentTransactionObserver> old = [store.observer retain];
    FinalizeIAP(&params);
    InitializeIAP(&params);
    Lua("iap.restore(done)");
    [old paymentQueue:(SKPaymentQueue*)store updatedTransactions:@[(SKPaymentTransaction*)Transaction(@"late")]];
    [old paymentQueueRestoreCompletedTransactionsFinished:(SKPaymentQueue*)store];
    [old release];
    Update();
    Lua("expect('')");
    Complete();
    Update();
    Lua("expect('ok0')");
}

int main()
{
    @autoreleasepool {
        store = [[TestQueue alloc] init];
        RunTest("[iap]\nauto_finish_transactions=0\n", TestRestore);
        [store release];
        puts("PASS: iOS restore");
    }
}
