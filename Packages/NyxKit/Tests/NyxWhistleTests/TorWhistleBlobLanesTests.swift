import Foundation
import NyxAttachments
import NyxDomain
import NyxOnion
import NyxProtocol
import NyxTestSupport
import Testing
import os

@testable import NyxWhistle

/// The blob lane of each whistle account: its grants go on the account's own link with the
/// organisation as `target`, its bytes through a Tor session of the account's isolation key, and
/// nothing of either for a whistle that is over. The port of nyx-android's
/// `TorWhistleBlobLanesTest`.
@Suite(.timeLimit(.minutes(1)))
struct TorWhistleBlobLanesTests {
  static let firstDid = "did:peer:2.EzFirstWhistle"
  static let secondDid = "did:peer:2.EzSecondWhistle"
  static let opener = "did:peer:2.EzOpener"
  static let thread = "did:peer:2.EzThread"
  static let handle = "0m2JeFP9JgrI1NtrYYWwSg"
  static let token = "ls4mZPN6trddg7k7TcC_39Rly5d0VH5zWJ1BNJo8lEo"
  static let hosts = TorBlobTransfersTests.hosts

  let threads = FakeThreads()
  let control = FakeWhistleControl()
  let sender = RecordingSender()
  let keys = Recorded<String>()
  let released = Recorded<String>()
  let folder = TemporaryFolder()
  /// The DIDs that write nothing yet.
  let held = Recorded<String>()
  /// Any entry makes the device one that leaves its mailboxes' blobs to expire.
  let linked = Recorded<Bool>()

  func lanes() throws -> TorWhistleBlobLanes {
    let sender = sender
    let keys = keys
    let released = released
    let held = held
    let linked = linked
    return TorWhistleBlobLanes(
      threads: threads, control: control,
      onionHosts: try OnionHosts.parse(Self.hosts.joined(separator: ",")), foreground: { true },
      firstWriteHeld: { held.values.contains($0) }, leavesBlobs: { !linked.values.isEmpty },
      newSender: { key in
        keys.append(key)
        return sender
      },
      release: { released.append($0) })
  }

  func lane(_ lanes: TorWhistleBlobLanes, _ conversationId: String = "c-1") async throws
    -> BlobLane
  {
    try #require(try await lanes.laneOf(conversationId: conversationId))
  }

  func upload(_ lane: BlobLane) async throws -> BlobControlResult<BlobUploadGrant> {
    try await lane.grants.requestUpload(ciphertextSize: 1_000, transports: [.relay])
  }

  func put(_ lane: BlobLane) async throws -> BlobPutResult {
    try FileManager.default.createDirectory(at: folder.url, withIntermediateDirectories: true)
    let file = folder.url.appending(path: "ciphertext-\(UUID().uuidString)")
    try Data(count: 1_000).write(to: file)
    return try await lane.uploads.put(
      target: .relay(handle: Self.handle, token: Self.token), ciphertextSize: 1_000, file: file,
      offset: 0, length: 1_000)
  }

  func notListed(_ connection: Int) -> ControlReply {
    ControlReply(result: .notSent(.featureNotListed), connectionId: connection)
  }

  @Test("should have no lane for a conversation that is not a whistle thread, or is not there")
  func noLane() async throws {
    threads.set("c-1", nil)

    let lanes = try lanes()

    #expect(try await lanes.laneOf(conversationId: "c-1") == nil)
    #expect(try await lanes.laneOf(conversationId: "gone") == nil)
  }

  @Test("should fail the lane and its calls when the thread cannot be read, not settle them")
  func readErrorIsNotClosed() async throws {
    threads.set(
      "c-1", WhistleThread(whistleDid: Self.firstDid, organisation: Self.opener, isOpen: true))
    let lanes = try lanes()
    let lane = try await lane(lanes)
    threads.fail("c-1")

    await #expect(throws: ThreadReadFailure.self) { try await lanes.laneOf(conversationId: "c-1") }
    await #expect(throws: ThreadReadFailure.self) { try await upload(lane) }
    await #expect(throws: ThreadReadFailure.self) { try await put(lane) }
    #expect(control.asked.isEmpty)
  }

  @Test("should ask a whistle thread's grants on its own account with its organisation as target")
  func asksOnTheAccount() async throws {
    threads.set(
      "c-1", WhistleThread(whistleDid: Self.firstDid, organisation: Self.opener, isOpen: true))
    control.answer(notListed(1))

    _ = try await upload(try await lane(try lanes()))

    let asked = try #require(control.asked.first)
    #expect(asked.whistleDid == Self.firstDid)
    #expect(asked.members.optString("target") == Self.opener)
  }

  @Test("should name the thread DID once the accept has bound it")
  func followsTheAccept() async throws {
    threads.set(
      "c-1", WhistleThread(whistleDid: Self.firstDid, organisation: Self.opener, isOpen: true))
    let lane = try await lane(try lanes())
    control.answer(notListed(1))
    control.answer(notListed(1))

    _ = try await upload(lane)
    threads.set(
      "c-1", WhistleThread(whistleDid: Self.firstDid, organisation: Self.thread, isOpen: true))
    _ = try await upload(lane)

    #expect(control.asked.map { $0.members.optString("target") } == [Self.opener, Self.thread])
  }

  @Test("should keep the judgement of two whistle accounts apart")
  func accountsApart() async throws {
    threads.set(
      "c-1", WhistleThread(whistleDid: Self.firstDid, organisation: Self.opener, isOpen: true))
    threads.set(
      "c-2", WhistleThread(whistleDid: Self.secondDid, organisation: Self.opener, isOpen: true))
    let lanes = try lanes()
    for connection in [1, 2] { control.answer(notListed(connection)) }
    control.answer(notListed(3))

    let first = try await lane(lanes, "c-1")
    _ = try await upload(first)
    let firstSecond = try await upload(first)
    let second = try await upload(try await lane(lanes, "c-2"))

    #expect(firstSecond.failure == .featureMissing(permanent: true))
    #expect(second.failure == .featureMissing(permanent: false))
    #expect(control.asked.map(\.whistleDid) == [Self.firstDid, Self.firstDid, Self.secondDid])
  }

  @Test("should build the sender of a transfer for the account's own isolation key")
  func isolationKey() async throws {
    threads.set(
      "c-1", WhistleThread(whistleDid: Self.firstDid, organisation: Self.opener, isOpen: true))

    let result = try await put(try await lane(try lanes()))

    #expect(result == .failed(.network))
    #expect(keys.values == [Self.firstDid])
    #expect(
      sender.requests.first?.url?.absoluteString == "http://\(Self.hosts[0])/blob/v1/\(Self.handle)"
    )
  }

  @Test(
    "a mailbox's transfers run on <DID>/blob, never on its link's key, and that key goes back after"
  )
  func mailboxBlobKey() async throws {
    threads.set(
      "c-1",
      WhistleThread(
        whistleDid: Self.firstDid, organisation: Self.opener, isOpen: true, isMailbox: true))

    _ = try await put(try await lane(try lanes()))

    #expect(keys.values == ["\(Self.firstDid)/blob"])
    #expect(released.values == ["\(Self.firstDid)/blob"])
  }

  @Test("the blob key of a mailbox is not given back while another transfer runs on it")
  func mailboxBlobKeyStaysWhileBusy() async throws {
    threads.set(
      "c-1",
      WhistleThread(
        whistleDid: Self.firstDid, organisation: Self.opener, isOpen: true, isMailbox: true))
    let lane = try await lane(try lanes())
    sender.hold()

    let first = Task { try await put(lane) }
    let second = Task { try await put(lane) }
    #expect(await waitUntil { sender.waiting == 2 })
    sender.release(1)
    #expect(await waitUntil { sender.waiting == 1 })
    try await Task.sleep(for: .milliseconds(100))

    #expect(released.values.isEmpty)
    sender.release(1)
    _ = try await first.value
    _ = try await second.value
    #expect(released.values == ["\(Self.firstDid)/blob"])
  }

  @Test(
    "a mailbox group's grants name no target, so one grant serves both other members of a 3-member group"
  )
  func mailboxGroupGrantsNameNoTarget() async throws {
    // A group's conversation holds only our own participant: no organisation
    threads.set(
      "c-1",
      WhistleThread(whistleDid: Self.firstDid, organisation: nil, isOpen: true, isMailbox: true))
    control.answer(notListed(1))
    control.answer(notListed(2))
    let lane = try await lane(try lanes())

    let upload = try await upload(lane)
    let download = try await lane.grants.requestDownload(
      blobId: Self.handle, ciphertextSize: 1_000, transports: [.relay])

    // The second connection to lack the feature makes it lacking for good: the download's
    #expect(upload.failure == .featureMissing(permanent: false))
    #expect(download.failure == .featureMissing(permanent: true))
    #expect(control.asked.count == 2)
    #expect(control.asked.allSatisfy { !$0.members.has("target") })
  }

  @Test("a whistle's transfers stay on the whistle DID and give nothing back")
  func whistleKeyIsUntouched() async throws {
    threads.set(
      "c-1", WhistleThread(whistleDid: Self.firstDid, organisation: Self.opener, isOpen: true))

    _ = try await put(try await lane(try lanes()))

    #expect(keys.values == [Self.firstDid])
    #expect(released.values.isEmpty)
  }

  @Test("should ask nothing of the link and send no byte for a whistle that is closed")
  func closedWhistle() async throws {
    threads.set(
      "c-1", WhistleThread(whistleDid: Self.firstDid, organisation: Self.opener, isOpen: false))
    let lane = try await lane(try lanes())

    let grant = try await upload(lane)
    let bytes = try await put(lane)

    #expect(grant.failure == .invalidRequest)
    #expect(bytes == .failed(.refused))
    #expect(control.asked.isEmpty)
    #expect(keys.values.isEmpty)
    #expect(sender.requests.isEmpty)
  }

  @Test("should refuse a thread that was closed or deleted after its lane was given, as before")
  func endsAfterTheLane() async throws {
    threads.set(
      "c-1", WhistleThread(whistleDid: Self.firstDid, organisation: Self.opener, isOpen: true))
    threads.set(
      "c-2", WhistleThread(whistleDid: Self.secondDid, organisation: Self.opener, isOpen: true))
    let lanes = try lanes()
    let closed = try await lane(lanes, "c-1")
    let deleted = try await lane(lanes, "c-2")
    threads.set(
      "c-1", WhistleThread(whistleDid: Self.firstDid, organisation: Self.opener, isOpen: false))
    threads.set("c-2", nil)

    for lane in [closed, deleted] {
      #expect(try await upload(lane).failure == .invalidRequest)
      #expect(try await put(lane) == .failed(.refused))
    }

    #expect(control.asked.isEmpty)
    #expect(keys.values.isEmpty)
  }

  @Test("should say a whistle account that has no peer to ask for has no target")
  func noOrganisation() async throws {
    threads.set("c-1", WhistleThread(whistleDid: Self.firstDid, organisation: nil, isOpen: true))

    let grant = try await upload(try await lane(try lanes()))

    #expect(grant.failure == .invalidRequest)
    #expect(control.asked.isEmpty)
  }

  @Test("should keep the judgement of blob/1 of an account across the lanes it is given")
  func judgementAcrossLanes() async throws {
    threads.set(
      "c-1", WhistleThread(whistleDid: Self.firstDid, organisation: Self.opener, isOpen: true))
    let lanes = try lanes()
    for connection in [1, 2] { control.answer(notListed(connection)) }

    _ = try await upload(try await lane(lanes))
    let second = try await upload(try await lane(lanes))

    #expect(second.failure == .featureMissing(permanent: true))
  }

  @Test("should dial the next onion host through a new lane once a host did not answer")
  func hostAcrossLanes() async throws {
    threads.set(
      "c-1", WhistleThread(whistleDid: Self.firstDid, organisation: Self.opener, isOpen: true))
    let lanes = try lanes()

    #expect(try await put(try await lane(lanes)) == .failed(.network))
    #expect(try await put(try await lane(lanes)) == .failed(.network))

    let dialled = sender.requests.compactMap { $0.url?.host() }
    #expect(dialled == [Self.hosts[0], Self.hosts[1]])
  }

  @Test("should forget the judgement of blob/1 and the onion host of every account when cleared")
  func clearForgets() async throws {
    threads.set(
      "c-1", WhistleThread(whistleDid: Self.firstDid, organisation: Self.opener, isOpen: true))
    let lanes = try lanes()
    for connection in [1, 2, 3] { control.answer(notListed(connection)) }
    _ = try await upload(try await lane(lanes))
    #expect(try await upload(try await lane(lanes)).failure == .featureMissing(permanent: true))
    _ = try await put(try await lane(lanes))

    lanes.clear()
    let grant = try await upload(try await lane(lanes))
    _ = try await put(try await lane(lanes))

    #expect(grant.failure == .featureMissing(permanent: false))
    #expect(sender.requests.last?.url?.host() == Self.hosts[0])
  }

  @Test("should ask nothing for a mailbox that writes nothing yet, neither a grant nor a delete")
  func heldMailbox() async throws {
    threads.set(
      "c-1",
      WhistleThread(
        whistleDid: Self.firstDid, organisation: Self.opener, isOpen: true, isMailbox: true))
    held.append(Self.firstDid)
    // What the link would answer, had anything been asked of it
    for connection in [1, 2] { control.answer(notListed(connection)) }
    let lanes = try lanes()

    let waiting = try await upload(try await lane(lanes))
    let grants = try #require(lanes.grantsOf(mailboxDid: Self.firstDid))
    _ = try await grants.delete(blobId: Self.handle)

    #expect(waiting.failure == .notSent(.notConnected))
    #expect(control.asked.isEmpty)
  }

  @Test("should ask no delete from a mailbox of a linked device, by its chat or by its DID")
  func linkedDeviceKeepsBlobs() async throws {
    threads.set(
      "c-1",
      WhistleThread(
        whistleDid: Self.firstDid, organisation: Self.opener, isOpen: true, isMailbox: true))
    linked.append(true)
    for connection in [1, 2] { control.answer(notListed(connection)) }
    let lanes = try lanes()

    let byChat = try await lane(lanes).grants.delete(blobId: Self.handle)
    let byDid = try await #require(lanes.grantsOf(mailboxDid: Self.firstDid))
      .delete(blobId: Self.handle)

    #expect(byChat.failure == nil)
    #expect(byDid.failure == nil)
    #expect(control.asked.isEmpty)
  }
}

/// The whistle threads a test sets, by conversation id.
final class FakeThreads: WhistleThreads {
  private let threads = OSAllocatedUnfairLock(initialState: [String: WhistleThread]())

  private let failing = OSAllocatedUnfairLock(initialState: Set<String>())

  func set(_ conversationId: String, _ thread: WhistleThread?) {
    threads.withLock { $0[conversationId] = thread }
  }

  func fail(_ conversationId: String) {
    failing.withLock { _ = $0.insert(conversationId) }
  }

  func thread(conversationId: String) async throws -> WhistleThread? {
    if failing.withLock({ $0.contains(conversationId) }) { throw ThreadReadFailure() }
    return threads.withLock { $0[conversationId] }
  }
}

struct ThreadReadFailure: Error {}
