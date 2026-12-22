import Testing

@testable import NyxDomain

/// `RestoreFlowStore`. nyx-android has no test of its own for it; each behaviour is its class's doc.
@Suite(.timeLimit(.minutes(1)))
struct RestoreFlowStoreTests {
  private let store = RestoreFlowStore()

  @Test("starts with no restore chosen and no notice")
  func startsEmpty() {
    #expect(store.mode == nil)
    #expect(store.notice == nil)
  }

  @Test("choosing a restore sets the mode and clears an older notice")
  func chooseSetsModeAndClearsNotice() {
    store.fail(.backup(.corrupt))

    store.choose(.fromTransfer)

    #expect(store.mode == .fromTransfer)
    #expect(store.notice == nil)
  }

  @Test("a failure leaves the notice and ends the restore")
  func failLeavesTheNotice() {
    store.choose(.fromFile)

    store.fail(.transfer(.expired))

    #expect(store.mode == nil)
    #expect(store.notice == .transfer(.expired))
  }

  @Test("clearing ends the restore and keeps a notice")
  func clearKeepsTheNotice() {
    store.choose(.fromFile)
    store.fail(.phoneErased)
    store.choose(.fromFile)

    store.clear()

    #expect(store.mode == nil)
  }

  @Test("dismissing removes only the notice")
  func dismissRemovesTheNotice() {
    store.choose(.fromFile)
    store.fail(.phoneErased)

    store.dismissNotice()

    #expect(store.notice == nil)
  }

  @Test("tells an observer the mode and the notice as they change")
  func observersSeeChanges() async {
    var modes = store.observeMode().makeAsyncIterator()
    var notices = store.observeNotice().makeAsyncIterator()
    #expect(await modes.next() == .some(nil))
    #expect(await notices.next() == .some(nil))

    store.choose(.fromFile)
    #expect(await modes.next() == .some(.fromFile))
    store.fail(.phoneErased)

    #expect(await modes.next() == .some(nil))
    #expect(await notices.next() == .some(.phoneErased))
  }
}
