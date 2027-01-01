import Foundation
import NyxFoundation
import NyxLogicTestSupport
import Testing

@testable import NyxDomain

/// The device-to-device transfer's domain types: nyx-android's `TransferState`, `TransferFailure`,
/// `TransferException` and `TransferLink`, and the fakes of its ports.
struct DeviceTransferStateTests {
  @Test("should end only in done or failed")
  func terminalStates() {
    let terminal: [DeviceTransferState] = [.done, .failed(.timedOut), .failed(.cancelled)]
    let running: [DeviceTransferState] = [
      .idle, .listening(qr: "qr"), .connecting, .paired(sas: "123456"), .confirmed,
      .streaming(bytes: 0),
    ]
    #expect(terminal.allSatisfy { $0.isTerminal })
    #expect(running.allSatisfy { !$0.isTerminal })
  }

  @Test("should have the failures of nyx-android")
  func failuresOfAndroid() {
    #expect(
      Set(DeviceTransferFailure.allCases) == [
        .invalidQr, .expired, .noNetwork, .unreachable, .refused, .authFailed, .sasRejected,
        .protocolViolation, .peerClosed, .timedOut, .cancelled, .io,
      ])
    #expect(DeviceTransferFailure.allCases.count == 12)
  }

  @Test("should say nothing of the QR or the digits in a description")
  func descriptionsHideTheSecrets() {
    let listening = DeviceTransferState.listening(qr: "SECRET-QR-TEXT")
    let paired = DeviceTransferState.paired(sas: "482913")
    for state in [listening, paired] {
      #expect(!"\(state)".contains("SECRET"))
      #expect(!"\(state)".contains("482913"))
      #expect(!String(reflecting: state).contains("SECRET"))
      #expect(!String(reflecting: state).contains("482913"))
    }
    #expect("\(listening)" == "listening")
    #expect("\(paired)" == "paired")
  }

  @Test("should compare states by what they carry")
  func equality() {
    #expect(DeviceTransferState.streaming(bytes: 5) == .streaming(bytes: 5))
    #expect(DeviceTransferState.streaming(bytes: 5) != .streaming(bytes: 6))
    #expect(DeviceTransferState.failed(.io) != .failed(.expired))
  }

  @Test("should carry its failure in an exception")
  func exception() {
    #expect(DeviceTransferException(.noNetwork).failure == .noNetwork)
    #expect(DeviceTransferException(.noNetwork) == DeviceTransferException(.noNetwork))
  }

  @Test("should say nothing of its key in the link's description")
  func linkDescription() {
    let link = TransferLink(key: SecretBytes(copying: [1, 2, 3]), stream: FakeArchiveSink())
    #expect("\(link)" == "TransferLink")
  }

  @Test("should keep the windows of nyx-android")
  func timing() {
    #expect(TransferTiming.qrTtlSeconds == 120)
    #expect(TransferTiming.importAck == .milliseconds(120_000))
  }
}

/// The fakes of the transfer ports behave as the real sessions' states do.
struct FakeTransferSessionsTests {
  @Test("should pair, confirm on the right digits and hand over the link")
  func senderHappyPath() async throws {
    let sender = FakeTransferSender()
    sender.setPairing(sas: "654321")
    #expect(sender.state == .idle)
    #expect(try await sender.open() == "fake-transfer-qr")
    #expect(sender.state == .listening(qr: "fake-transfer-qr"))
    sender.pair()
    #expect(sender.state == .paired(sas: "654321"))
    #expect(!sender.confirmSas("111111"))
    #expect(sender.confirmSas("654321"))
    // The confirmation starts the stream, as the real session's does
    #expect(sender.state == .streaming(bytes: 0))
    _ = try await sender.awaitChannel()
    #expect(sender.state == .streaming(bytes: 0))
  }

  @Test("should end in sasRejected on the third wrong entry")
  func senderRejects() async throws {
    let sender = FakeTransferSender()
    _ = try await sender.open()
    sender.pair()
    for _ in 0..<3 { #expect(!sender.confirmSas("000000")) }
    #expect(sender.state == .failed(.sasRejected))
    await #expect(throws: DeviceTransferException(.sasRejected)) { try await sender.awaitChannel() }
  }

  @Test("should fail open with the failure it was given")
  func senderFailsOpen() async {
    let sender = FakeTransferSender()
    sender.failOpen(with: .noNetwork)
    await #expect(throws: DeviceTransferException(.noNetwork)) { _ = try await sender.open() }
    #expect(sender.state == .failed(.noNetwork))
  }

  @Test("should cancel into failed(cancelled) once")
  func cancelIsFinal() async throws {
    let receiver = FakeTransferReceiver()
    try await receiver.connect(qr: "qr")
    receiver.cancel()
    receiver.emit(.done)
    #expect(receiver.calls == [.connect("qr"), .cancel])
  }

  @Test("should queue the sessions a test hands out, and make plain ones after them")
  func sessionsQueue() {
    let sessions = FakeTransferSessions()
    let queued = FakeTransferSender()
    sessions.enqueue(queued)
    #expect(sessions.newSender() === queued)
    #expect(sessions.newSender() !== queued)
    #expect(sessions.senders.count == 2)
    _ = sessions.newReceiver()
    #expect(sessions.receivers.count == 1)
  }

  @Test("should record the hold and the release")
  func holdCalls() async {
    let hold = FakeSocketHold()
    await hold.holdDown()
    hold.release(reconnect: true)
    #expect(hold.calls == [.holdDown, .release(reconnect: true)])
  }

  @Test("should hand out an archive in chunks and take one in whole")
  func archiveStreams() throws {
    let source = FakeArchiveSource(Data([1, 2, 3, 4, 5]), chunk: 2)
    var buffer = [UInt8](repeating: 0, count: 8)
    var counts: [Int] = []
    for _ in 0..<4 {
      counts.append(try buffer.withUnsafeMutableBytes { try source.read(into: $0) })
    }
    #expect(counts == [2, 2, 1, 0])
    let sink = FakeArchiveSink()
    try Data([9, 8]).withUnsafeBytes { try sink.write($0) }
    try sink.close()
    #expect(sink.written == Data([9, 8]))
    #expect(sink.closeCount == 1)
  }
}
