import NyxLogicTestSupport
import NyxProtocol
import Testing
import os

@testable import NyxDomain

/// The tests of `ReadvertiseReceiveDidsUseCaseTests` on concurrency and stopping; not on Android; fixtures.
extension ReadvertiseReceiveDidsUseCaseTests {
  // MARK: Concurrency and stopping

  @Test("should never have more than four advertises in flight")
  func neverMoreThanFourInFlight() async throws {
    // Given ten DIDs whose advertises park until released
    let dids = (1...10).map { "did:peer:2.Ez6LSconversation\($0)" }
    givenSources(conversation: dids)
    parkEveryAdvertise()

    // When
    let pass = Task { try await useCase() }
    #expect(await waitUntil { routing.started.count == 4 })

    // Then four start, in list order, and the rest wait for a free slot
    #expect(Set(routing.started) == Set(dids.prefix(4)))
    #expect(routing.inFlight == 4)

    // And each finished advertise lets exactly one more start
    for index in dids.indices {
      routing.gate(dids[index]).open()
      let expected = min(dids.count, index + 5)
      #expect(await waitUntil { routing.started.count == expected })
      #expect(routing.started.count == expected)
    }
    #expect(try await pass.value == .init(total: 10, failed: 0, skipped: 0))
    #expect(Array(routing.started.dropFirst(4)) == Array(dids.dropFirst(4)))
    #expect(routing.maxInFlight == 4)
  }

  @Test("should stop starting advertises once the connection drops")
  func stopsOnceTheConnectionDrops() async throws {
    // Given six DIDs, four of them in flight; a fifth or sixth would not park, so a regression
    // shows as a start rather than a hang
    let dids = (1...6).map { "did:peer:2.Ez6LSconversation\($0)" }
    givenSources(conversation: dids)
    let parked = Array(dids.prefix(4))
    let routing = routing
    routing.outcome = { did in
      if parked.contains(did) { try await routing.gate(did).wait() }
      return .success(())
    }
    let pass = Task { try await useCase() }
    #expect(await waitUntil { routing.inFlight == 4 })

    // When the connection drops and a slot frees up
    webSocketRepository.connected = false
    routing.gate(dids[0]).open()

    // Then nothing new starts; the next connect runs a fresh pass
    for did in dids.dropFirst().prefix(3) { routing.gate(did).open() }
    #expect(try await pass.value == .init(total: 6, failed: 0, skipped: 2))
    #expect(Set(routing.started) == Set(parked))
    #expect(routing.started.count == 4)
  }

  @Test("should advertise nothing when the connection is already down")
  func advertisesNothingWhenDown() async throws {
    // Given
    givenSources(whistle: [Self.whistle1], conversation: [Self.direct1])
    webSocketRepository.connected = false

    // When
    let summary = try await useCase()

    // Then
    #expect(routing.started.isEmpty)
    #expect(summary == .init(total: 2, failed: 0, skipped: 2))
  }

  @Test("should stop advertising when the pass is cancelled")
  func stopsWhenCancelled() async throws {
    // Given six DIDs, four of them parked mid-advertise
    let dids = (1...6).map { "did:peer:2.Ez6LSconversation\($0)" }
    givenSources(conversation: dids)
    parkEveryAdvertise()
    let pass = Task { try await useCase() }
    #expect(await waitUntil { routing.inFlight == 4 })

    // When the caller abandons the pass, as a reconnect flap does
    pass.cancel()

    // Then the in-flight advertises are cancelled and no further one starts
    await #expect(throws: CancellationError.self) { try await pass.value }
    #expect(routing.inFlight == 0)
    #expect(Set(routing.started) == Set(dids.prefix(4)))
    #expect(routing.started.count == 4)
  }

  // MARK: Not on Android

  @Test("should count a stray cancellation from a source read as an unreadable source")
  func strayCancellationFromASourceIsUnreadable() async throws {
    inviteRepository.stub { $0.pendingInviteDids = { throw CancellationError() } }
    givenSources(conversation: [Self.direct1])

    let summary = try await useCase()

    #expect(routing.started == [Self.direct1])
    #expect(summary == .init(total: 1, failed: 0, skipped: 0))
    #expect(
      sink.messages(at: .warning) == ["Could not read invite receive DIDs: CancellationError"])
  }

  @Test("should count a stray cancellation from the sweep as a failed sweep")
  func strayCancellationFromTheSweepIsAFailedSweep() async throws {
    routing.attributes = true
    inviteRepository.stub { $0.sweepExpiredInvites = { throw CancellationError() } }
    givenSources(conversation: [Self.direct1])

    let summary = try await useCase()

    #expect(routing.started == [Self.direct1])
    #expect(summary == .init(total: 1, failed: 0, skipped: 0))
    #expect(sink.messages(at: .warning) == ["Could not sweep expired invites: CancellationError"])
  }

  @Test("should rethrow the cancellation of a pass that is reading a source")
  func rethrowsCancellationDuringASourceRead() async throws {
    let reading = TestGate()
    inviteRepository.stub {
      $0.pendingInviteDids = {
        reading.open()
        try await awaitCancellation()
      }
    }
    givenSources(conversation: [Self.direct1])
    let pass = Task { try await useCase() }
    try await reading.wait()

    pass.cancel()

    await #expect(throws: CancellationError.self) { try await pass.value }
    #expect(routing.conversationReads == 0)
    #expect(routing.started.isEmpty)
  }

  @Test("should rethrow the cancellation of a pass that is sweeping expired invites")
  func rethrowsCancellationDuringTheSweep() async throws {
    routing.attributes = true
    let sweeping = TestGate()
    inviteRepository.stub {
      $0.sweepExpiredInvites = {
        sweeping.open()
        try await awaitCancellation()
      }
    }
    givenSources(conversation: [Self.direct1])
    let pass = Task { try await useCase() }
    try await sweeping.wait()

    pass.cancel()

    await #expect(throws: CancellationError.self) { try await pass.value }
    #expect(!inviteRepository.calls.contains(.pendingInviteDids))
    #expect(routing.started.isEmpty)
  }

  @Test("should log the counts of a pass, at debug when every DID went and as a warning otherwise")
  func logsCountsOnly() async throws {
    givenSources(conversation: [Self.direct1, Self.group1])
    routing.outcome = { did in
      did == Self.group1
        ? .error(.networkError(message: "Timeout waiting for server ACK")) : .success(())
    }

    _ = try await useCase()
    routing.outcome = { _ in .success(()) }
    _ = try await useCase()

    #expect(
      sink.messages(at: .warning) == ["Re-advertised 1/2 receive DID(s), 1 failed, 0 skipped"])
    #expect(sink.messages(at: .debug) == ["Re-advertised 2/2 receive DID(s), 0 failed, 0 skipped"])
  }

  @Test("should rethrow the cancellation of the readvertise loop")
  func readvertiseLoopRethrowsCancellation() async throws {
    givenSources(conversation: [Self.direct1])
    let running = startReadvertising()
    #expect(await waitUntil { passes == 1 })

    running.cancel()

    await #expect(throws: CancellationError.self) { try await running.value }
  }

  // MARK: - Fixtures

  func givenSources(
    whistle: [String] = [], invite: [String] = [], conversation: [String] = []
  ) {
    // A whistle DID has no source of its own any more: the first source takes the DIDs this test
    // lists first
    let invites = whistle + invite
    if !invites.isEmpty { inviteRepository.stub { $0.pendingInviteDids = { invites } } }
    routing.conversationDids = conversation
  }

  /// How many passes ended: each logs its counts once.
  var passes: Int {
    sink.messages.filter { $0.hasPrefix("Re-advertised ") }.count
  }

  /// Every advertise parks on its DID's gate until the test opens it.
  func parkEveryAdvertise() {
    let routing = routing
    routing.outcome = { did in
      try await routing.gate(did).wait()
      return .success(())
    }
  }

  /// `readvertiseUntilCancelled()` in a task of its own, as the connection's scope runs it.
  func startReadvertising() -> Task<Void, any Error> {
    let useCase = useCase
    return Task { try await useCase.readvertiseUntilCancelled() }
  }

  /// A pass whose advertises park on their gates, with its start order checked window by window
  /// as Android's test of the cap checks it: the first four in flight as a set, then, as each
  /// advertise is released in list order, exactly the next DID.
  func passInWindows(
    _ expected: [String], sourceLocation: SourceLocation = #_sourceLocation
  ) async throws -> ReadvertiseReceiveDidsUseCase.Summary {
    parkEveryAdvertise()
    let pass = Task { try await useCase() }
    let window = ReadvertiseReceiveDidsUseCase.maxInFlight
    let first = min(window, expected.count)
    #expect(await waitUntil { routing.started.count == first }, sourceLocation: sourceLocation)
    #expect(Set(routing.started) == Set(expected.prefix(first)), sourceLocation: sourceLocation)
    for index in expected.indices {
      routing.gate(expected[index]).open()
      let next = min(expected.count, index + window + 1)
      #expect(await waitUntil { routing.started.count == next }, sourceLocation: sourceLocation)
    }
    let summary = try await pass.value
    #expect(
      Array(routing.started.dropFirst(window)) == Array(expected.dropFirst(window)),
      sourceLocation: sourceLocation)
    return summary
  }

  /// `started` is `expected` in the order a pass guarantees: the same DIDs, the first window of
  /// four in any order, and each later DID after every DID more than three places ahead of it.
  func expectInWindows(
    _ started: [String], _ expected: [String], sourceLocation: SourceLocation = #_sourceLocation
  ) {
    let window = ReadvertiseReceiveDidsUseCase.maxInFlight
    #expect(started.count == expected.count, sourceLocation: sourceLocation)
    #expect(Set(started) == Set(expected), sourceLocation: sourceLocation)
    guard started.count == expected.count, Set(started) == Set(expected) else { return }
    for (index, did) in expected.enumerated() {
      let position = started.firstIndex(of: did) ?? 0
      let overtaken = expected[..<index].filter { (started.firstIndex(of: $0) ?? 0) > position }
      #expect(
        overtaken.count < window, "\(did) began ahead of \(overtaken.count) earlier DIDs",
        sourceLocation: sourceLocation)
    }
  }
}
