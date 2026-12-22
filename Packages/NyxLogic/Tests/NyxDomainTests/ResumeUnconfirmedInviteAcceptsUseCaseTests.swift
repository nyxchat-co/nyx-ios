import NyxFoundation
import NyxLogicTestSupport
import Testing
import os

@testable import NyxDomain

/// `ResumeUnconfirmedInviteAcceptsUseCase`: nyx-android's `ResumeUnconfirmedInviteAcceptsUseCaseTest`.
/// It hands the work to the repository, keeps a failure from stopping the rest of the outbox
/// replay, and lets cancellation through. While its connection lasts, it tries again a fixed delay
/// after each accept that goes unconfirmed, and only then. Each accept a pass commits asks for our
/// features to go to its peer.
///
/// The retry delay goes through a `VirtualTime` the tests move by hand, Android's `advanceTimeBy`;
/// the passes run on real threads, so each step waits, with a deadline, for the pass or the wait it
/// expects. The cues come from `FakeInviteRepository.emitUnconfirmed()`, with the repository's
/// buffer of one.
@Suite(.timeLimit(.minutes(1)))
struct ResumeUnconfirmedInviteAcceptsUseCaseTests {
  private static let retryDelay = AppConstants.Invite.unconfirmedAcceptRetryDelay

  private let inviteRepository = FakeInviteRepository()
  private let outbox = FakeControlOutboxRepository()
  private let time = VirtualTime()
  private let sink = RecordingLogSink()

  private var useCase: ResumeUnconfirmedInviteAcceptsUseCase {
    let time = time
    return ResumeUnconfirmedInviteAcceptsUseCase(
      inviteRepository: inviteRepository,
      owePeerProfile: OwePeerProfileUseCase(
        controlOutbox: outbox, flush: FlushControlOutboxUseCase(repository: outbox)),
      sleep: { try await time.sleep(for: $0) },
      log: NyxLog(.contacts, sink: sink, debugLevelsEnabled: true))
  }

  private var passes: Int {
    inviteRepository.calls.filter { $0 == .resumeUnconfirmedAccepts }.count
  }

  /// Starts `resumeUntilCancelled()` and waits for its first pass and its cue reader.
  private func startOutbox() async -> Task<Void, any Error> {
    let useCase = useCase
    let outbox = Task { try await useCase.resumeUntilCancelled() }
    #expect(await waitUntil { passes == 1 && inviteRepository.unconfirmedReaderCount == 1 })
    return outbox
  }

  @Test("should resume the accepts the repository has recorded")
  func resumes() async throws {
    inviteRepository.stub { stubs in stubs.resumeUnconfirmedAccepts = { _ in 1 } }

    try await useCase()

    #expect(inviteRepository.calls == [.resumeUnconfirmedAccepts])
  }

  @Test("should owe our name to each peer of an accept a pass commits")
  func owesEachCommit() async throws {
    inviteRepository.stub { stubs in
      stubs.resumeUnconfirmedAccepts = { onCommitted in
        onCommitted("conversation-1")
        onCommitted("conversation-2")
        return 2
      }
    }

    try await useCase()

    // Our name goes to each peer on a task of its own
    #expect(
      await waitUntil {
        Set(outbox.calls.filter { $0 != .flush }) == [
          .owePeerProfile(conversationId: "conversation-1", handshake: true),
          .owePeerProfile(conversationId: "conversation-2", handshake: true),
        ]
      })
  }

  @Test("should swallow a failure so the rest of the outbox still replays")
  func swallowsFailure() async throws {
    inviteRepository.stub { stubs in
      stubs.resumeUnconfirmedAccepts = { _ in throw TestFailure("store unavailable") }
    }

    // Returns normally, and names only the error's type.
    try await useCase()
    #expect(
      sink.messages(at: .warning) == ["Could not resume unconfirmed invite accepts: TestFailure"])
  }

  @Test("should propagate cancellation of the outbox replay")
  func propagatesCancellation() async {
    // The connection drops and the replay is cancelled.
    inviteRepository.stub { stubs in
      stubs.resumeUnconfirmedAccepts = { _ in throw CancellationError() }
    }

    await #expect(throws: CancellationError.self) { try await useCase() }
    #expect(sink.messages(at: .warning).isEmpty)
  }

  @Test("should run one pass at once and no more while every accept is confirmed")
  func onePassWhileConfirmed() async throws {
    inviteRepository.stub { stubs in stubs.resumeUnconfirmedAccepts = { _ in 0 } }

    // The connection holds for a long time.
    let outbox = await startOutbox()
    time.advance(by: Self.retryDelay * 10)

    // There is no polling: one pass, on connect, and no wait for another.
    #expect(passes == 1)
    #expect(time.sleeperCount == 0)
    outbox.cancel()
    await #expect(throws: CancellationError.self) { try await outbox.value }
  }

  @Test("should try again after the retry delay when an accept goes unconfirmed")
  func retriesAfterDelay() async throws {
    inviteRepository.stub { stubs in stubs.resumeUnconfirmedAccepts = { _ in 0 } }
    let outbox = await startOutbox()

    // An accept from the prompt goes unconfirmed on the socket that stays up.
    inviteRepository.emitUnconfirmed()
    #expect(await waitUntil { time.sleeperCount == 1 })

    // A pass follows the retry delay, not before.
    time.advance(by: Self.retryDelay - .milliseconds(1))
    #expect(time.sleeperCount == 1)
    #expect(passes == 1)
    time.advance(by: .milliseconds(2))
    #expect(await waitUntil { passes == 2 })

    outbox.cancel()
    await #expect(throws: CancellationError.self) { try await outbox.value }
  }

  @Test("should retry an accept its own first pass leaves unconfirmed")
  func retriesFirstPassCue() async throws {
    // A first pass whose accept goes unconfirmed, cueing a retry while it runs.
    let inviteRepository = inviteRepository
    let count = OSAllocatedUnfairLock(initialState: 0)
    inviteRepository.stub { stubs in
      stubs.resumeUnconfirmedAccepts = { _ in
        if count.withLock({ count in
          count += 1
          return count
        }) == 1 {
          inviteRepository.emitUnconfirmed()
        }
        return 0
      }
    }

    let outbox = await startOutbox()
    #expect(await waitUntil { time.sleeperCount == 1 })
    time.advance(by: Self.retryDelay + .milliseconds(1))

    // The cue was not missed, and the second pass ends the retries.
    #expect(await waitUntil { passes == 2 }, "Expected 2 passes but was \(passes)")
    time.advance(by: Self.retryDelay * 10)
    #expect(time.sleeperCount == 0)
    #expect(passes == 2, "Expected no more passes but was \(passes)")

    outbox.cancel()
    await #expect(throws: CancellationError.self) { try await outbox.value }
  }

  @Test("should stop retrying when cancelled with its connection")
  func stopsWhenCancelled() async throws {
    inviteRepository.stub { stubs in stubs.resumeUnconfirmedAccepts = { _ in 0 } }
    let outbox = await startOutbox()
    inviteRepository.emitUnconfirmed()
    #expect(await waitUntil { time.sleeperCount == 1 })

    // The connection drops during the retry delay.
    outbox.cancel()
    await #expect(throws: CancellationError.self) { try await outbox.value }
    time.advance(by: Self.retryDelay * 2)

    // The retry is left to the next connect.
    #expect(passes == 1)
    #expect(time.sleeperCount == 0)
    #expect(await waitUntil { inviteRepository.unconfirmedReaderCount == 0 })
  }
}
