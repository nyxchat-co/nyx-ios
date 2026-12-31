import NyxTestSupport
import Testing

@testable import NyxAttachments

/// The blobs of a mailbox chat, asked of its mailbox once its link is up.
@Suite(.timeLimit(.minutes(1)))
struct MailboxBlobDeletesTests {
  @Test("a delete its mailbox could not be asked for is asked when that link authenticates")
  func heldUntilTheLinkIsUp() async throws {
    let grants = FakeBlobGrants()
    let lanes = FakeWhistleBlobLanes()
    lanes.mailboxes = ["mbx": grants]
    let (linkUps, linkUp) = AsyncStream<String>.makeStream()
    let deletes = MailboxBlobDeletes(lanes: { lanes }, linkUps: { linkUps })
    grants.answerDelete(.failed(.notSent(.notConnected)))

    await deletes.delete([testBlobID], of: "mbx")
    #expect(grants.deleted == [testBlobID])

    // Another mailbox's link says nothing of this one
    linkUp.yield("other")
    linkUp.yield("mbx")
    for _ in 0..<200 where grants.deleted.count < 2 { try await Task.sleep(for: .milliseconds(10)) }
    #expect(grants.deleted == [testBlobID, testBlobID])

    // Answered: nothing is left to ask
    linkUp.yield("mbx")
    try await Task.sleep(for: .milliseconds(100))
    #expect(grants.deleted == [testBlobID, testBlobID])
  }
}
