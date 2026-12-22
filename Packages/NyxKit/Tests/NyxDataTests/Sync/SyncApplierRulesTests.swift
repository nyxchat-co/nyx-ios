import NyxProtocol
import Testing

@testable import NyxData

/// Who may send what (navia's `docs/protocol.md`, 7.7), as the applier enforces it.
struct SyncApplierRulesTests {
  @Test(
    "an item is kept or dropped by its sender",
    arguments: [
      // kind, senderIsMain, receiverIsMain, kept
      (SyncKind.sent, false, true, true), (.sent, true, false, true),
      (.read, false, false, true), (.conv, false, true, true), (.settings, false, true, true),
      (.localDelete, false, false, true), (.contact, false, true, true),
      (.recv, true, false, true), (.recv, false, true, false),
      (.lists, true, false, true), (.lists, false, true, false),
      (.snapshot, false, true, false), (.tokens, false, true, false),
      (.ring, false, true, false), (.answer, false, true, false),
      (.unlink, false, true, false), (.accountDelete, false, true, false),
      (.deviceKeys, false, true, true), (.deviceKeys, false, false, false),
      (.deviceKeys, true, false, false), (.ask, false, true, true), (.ask, false, false, false),
      (.ask, true, true, false),
    ])
  func allows(kind: SyncKind, senderIsMain: Bool, receiverIsMain: Bool, kept: Bool) {
    #expect(
      SyncApplier.allows(kind, senderIsMain: senderIsMain, receiverIsMain: receiverIsMain) == kept)
  }
}
