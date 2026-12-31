import NyxDomain
import Testing
import os

@Suite("IncomingSyncHandler")
struct IncomingSyncHandlerTests {
  private struct Frames: SyncFramesRepository {
    let seen: OSAllocatedUnfairLock<[String]>

    func applySync(messageJson: String) async throws { seen.withLock { $0.append("sync") } }
    func checkStaleList(messageJson: String) async throws { seen.withLock { $0.append("list") } }
  }

  @Test("tells that a link pair was heard once its frame is taken, and of no other frame")
  func heardAfterAFrameOfAPair() async throws {
    let seen = OSAllocatedUnfairLock(initialState: [String]())
    let handler = IncomingSyncHandler(
      repository: Frames(seen: seen), heard: { seen.withLock { $0.append("heard") } })

    try await handler.handleMessage(#"{"type":"https://didcomm.org/navia/1.0/sync"}"#)
    try await handler.handleMessage(#"{"type":"https://example.org/protocols/basic/1.0/message"}"#)

    #expect(seen.withLock { $0 } == ["sync", "heard", "list"])
  }
}
