import NyxFoundation
import NyxLogicTestSupport
import Testing
import os

@testable import NyxDomain

/// `PrivacyLevel` and `SetPrivacyLevelUseCase`: what each level means to the code that reads it,
/// what each move runs (the route and the push registration), and that a level whose side effect
/// fails is put back.
@Suite(.timeLimit(.minutes(1)))
struct SetPrivacyLevelUseCaseTests {
  private let routes = FakeMediatorRouteRepository()
  private let registration = FakePushRegistrationRepository()

  private func useCase(_ routes: FakeMediatorRouteRepository) -> SetPrivacyLevelUseCase {
    SetPrivacyLevelUseCase(routes: routes, push: registration)
  }

  /// What a change of the level asked of the devices to unlink, with the level each step saw.
  private final class Unlinking: RelinkOnRaise {
    private struct Unwritten: Error {}

    private let log = OSAllocatedUnfairLock(initialState: [String]())
    private let routes: FakeMediatorRouteRepository
    private let refusesToNote: Bool

    init(_ routes: FakeMediatorRouteRepository, refusesToNote: Bool = false) {
      self.routes = routes
      self.refusesToNote = refusesToNote
    }

    var steps: [String] { log.withLock { $0 } }

    func owe(_ ids: [String]) async throws {
      if refusesToNote { throw Unwritten() }
      let level = routes.privacyLevel
      log.withLock { $0.append("owe \(ids.joined(separator: ",")) at \(level)") }
    }

    func finish() async throws {
      let level = routes.privacyLevel
      log.withLock { $0.append("finish at \(level)") }
    }
  }

  private func unlinking(
    _ routes: FakeMediatorRouteRepository, refusesToNote: Bool = false
  ) -> (SetPrivacyLevelUseCase, Unlinking) {
    let relink = Unlinking(routes, refusesToNote: refusesToNote)
    let useCase = useCase(routes)
    useCase.setRelink { relink }
    return (useCase, relink)
  }

  @Test("the yes to unlink is noted before the raise and finished once it holds")
  func yesIsNotedBeforeTheRaise() async {
    let (useCase, relink) = unlinking(routes)

    #expect(await useCase(.maximum, unlinking: ["d1", "d2"]) == .applied)

    #expect(relink.steps == ["owe d1,d2 at standard", "finish at maximum"])
  }

  @Test("a raise that did not take is finished at the level it left")
  func failedRaiseFinishesBelow() async {
    let routes = FakeMediatorRouteRepository()
    routes.raiseFails(true)
    let (useCase, relink) = unlinking(routes)

    #expect(await useCase(.maximum, unlinking: ["d1"]) == .notChanged)

    #expect(relink.steps == ["owe d1 at standard", "finish at standard"])
  }

  @Test("a move below maximum notes nothing, and a yes that cannot be noted moves nothing")
  func onlyMaximumNotes() async {
    let (useCase, relink) = unlinking(routes)
    #expect(await useCase(.tor, unlinking: ["d1"]) == .applied)
    #expect(relink.steps == ["finish at tor"])

    let refused = FakeMediatorRouteRepository()
    let (unwritten, _) = unlinking(refused, refusesToNote: true)
    #expect(await unwritten(.maximum, unlinking: ["d1"]) == .failed)
    #expect(refused.calls.isEmpty)
  }

  @Test("a yes given at maximum is noted and finished, and what was left is finished again")
  func yesAtMaximum() async {
    let (useCase, relink) = unlinking(FakeMediatorRouteRepository(level: .maximum))

    await useCase.unlinkAtMaximum(["d1"])
    await useCase.finishRelink()

    #expect(relink.steps == ["owe d1 at maximum", "finish at maximum", "finish at maximum"])
  }

  @Test("each level maps to the flags its consumers read")
  func flags() {
    let table: [(PrivacyLevel, tor: Bool, maximum: Bool, push: Bool)] = [
      (.standard, false, false, true), (.tor, true, false, true), (.maximum, true, true, false),
    ]
    for row in table {
      #expect(row.0.torForAll == row.tor)
      #expect(row.0.maxAnonymity == row.maximum)
      #expect(row.0.pushAllowed == row.push)
    }
  }

  @Test("each move runs the route and the push registration")
  func moves() async {
    let table: [(from: PrivacyLevel, to: PrivacyLevel, push: Bool?)] = [
      (.standard, .tor, nil), (.standard, .maximum, false), (.tor, .maximum, false),
      (.maximum, .tor, true), (.maximum, .standard, true), (.tor, .standard, nil),
    ]
    for move in table {
      let routes = FakeMediatorRouteRepository(level: move.from)
      let registration = FakePushRegistrationRepository()
      let useCase = SetPrivacyLevelUseCase(routes: routes, push: registration)

      let result = await useCase(move.to)

      #expect(result == .applied, "\(move)")
      #expect(routes.calls == [move.to], "\(move)")
      #expect(
        registration.calls == (move.push.map { [.pushAllowanceChanged($0)] } ?? []), "\(move)")
    }
  }

  @Test("a raise is announced before the level moves, and until the change is over")
  func raiseIsAnnounced() async {
    let routes = FakeMediatorRouteRepository()
    let seen = OSAllocatedUnfairLock(initialState: [String]())
    routes.holdBeforeLevelMoves {
      seen.withLock { $0.append("\(routes.privacyLevel) \(routes.raisePendingCalls)") }
    }

    #expect(await useCase(routes)(.tor) == .applied)

    #expect(seen.withLock { $0 } == ["standard [true]"])
    #expect(routes.raisePendingCalls == [true, false])
  }

  @Test("a raise that changes nothing ends its mark, and a lowering marks none")
  func raiseMarkEnds() async {
    let refused = FakeMediatorRouteRepository()
    refused.raiseFails(true)
    #expect(await useCase(refused)(.tor) == .notChanged)
    #expect(refused.raisePendingCalls == [true, false])

    let lowered = FakeMediatorRouteRepository(level: .tor)
    #expect(await useCase(lowered)(.standard) == .applied)
    #expect(lowered.raisePendingCalls.isEmpty)
  }

  @Test("a raise made past the change is announced around the write")
  func raisingAnnounces() async {
    let routes = FakeMediatorRouteRepository()
    var seen: [[Bool]] = []

    await useCase(routes).raising { seen.append(routes.raisePendingCalls) }

    #expect(seen == [[true]])
    #expect(routes.raisePendingCalls == [true, false])
  }

  @Test("a lowering put back is a raise too, and is announced")
  func loweringPutBack() async {
    let routes = FakeMediatorRouteRepository(level: .maximum)
    let seen = OSAllocatedUnfairLock(initialState: [String]())
    registration.stub { $0.pushAllowanceChanged = { _ in throw TestFailure("read-only") } }
    routes.holdBeforeLevelMoves {
      seen.withLock { $0.append("\(routes.privacyLevel) \(routes.raisePendingCalls)") }
    }

    #expect(await useCase(routes)(.standard) == .failed)

    #expect(seen.withLock { $0 } == ["maximum []", "standard [true]"])
    #expect(routes.raisePendingCalls == [true, false])
    #expect(routes.privacyLevel == .maximum)
  }

  @Test("a push that cannot be moved puts the level back")
  func failedPush() async {
    registration.stub { $0.pushAllowanceChanged = { _ in throw TestFailure("read-only") } }
    let routes = FakeMediatorRouteRepository(level: .tor)

    #expect(await useCase(routes)(.maximum) == .failed)

    #expect(routes.privacyLevel == .tor)
    #expect(routes.calls == [.maximum, .tor])
  }

  @Test("a lowering the route refuses runs nothing else")
  func refusedLowering() async {
    let routes = FakeMediatorRouteRepository(level: .maximum)
    routes.lowerFails(true)

    #expect(await useCase(routes)(.standard) == .notChanged)

    #expect(registration.calls.isEmpty)
    #expect(routes.privacyLevel == .maximum)
  }

  @Test("a raise that could not be stored is in force, says so, and still moves the push")
  func unstoredRaise() async {
    let routes = FakeMediatorRouteRepository()
    routes.raiseUnstored(true)

    #expect(await useCase(routes)(.maximum) == .notSaved)

    #expect(routes.privacyLevel == .maximum)
    #expect(registration.calls == [.pushAllowanceChanged(false)])
  }

  @Test("the same level again does nothing")
  func sameLevel() async {
    let routes = FakeMediatorRouteRepository(level: .tor)

    #expect(await useCase(routes)(.tor) == .applied)

    #expect(routes.calls.isEmpty)
  }

  @Test("two changes at once run one after the other, each from the level the one before left")
  func serialized() async {
    let routes = FakeMediatorRouteRepository()
    let gate = AsyncLock()
    try? await gate.lock()
    registration.stub { $0.pushAllowanceChanged = { _ in try await gate.withLock {} } }
    let useCase = useCase(routes)

    let first = Task { await useCase(.maximum) }
    #expect(await waitUntil { routes.calls == [.maximum] })
    let second = Task { await useCase(.tor) }
    var busy = false
    for await value in useCase.switching() {
      busy = value
      break
    }
    // The second has had every chance to run: it must still wait
    try? await Task.sleep(for: .milliseconds(50))
    #expect(routes.calls == [.maximum])
    #expect(busy)

    gate.unlock()
    _ = await first.value
    _ = await second.value

    #expect(routes.calls == [.maximum, .tor])
    #expect(routes.privacyLevel == .tor)
  }

  @Test("a level the person chose is told to the other devices once; the same level is not")
  func toldToTheOtherDevices() async {
    let sync = LevelSyncLog()
    let routes = FakeMediatorRouteRepository(level: .standard)
    let useCase = useCase(routes)
    useCase.setSyncRecorder(sync)

    _ = await useCase(.tor)
    _ = await useCase(.tor)

    #expect(sync.levels == ["medium"])
  }

  private func linked(
    _ routes: FakeMediatorRouteRepository, main: PrivacyLevel?, _ sync: LevelSyncLog
  ) -> SetPrivacyLevelUseCase {
    let useCase = useCase(routes)
    useCase.setSyncRecorder(sync)
    useCase.setRole { .linked(mainLevel: main) }
    return useCase
  }

  @Test("a linked device goes down to the level of its main device and no lower, and tells nobody")
  func linkedLowering() async throws {
    let table: [(main: PrivacyLevel?, to: PrivacyLevel, result: PrivacyLevelResult)] = [
      (.standard, .standard, .applied), (.standard, .tor, .applied), (.tor, .tor, .applied),
      (.tor, .standard, .belowMain), (.maximum, .tor, .belowMain), (nil, .tor, .belowMain),
    ]
    for row in table {
      let routes = FakeMediatorRouteRepository(level: .maximum)
      let sync = LevelSyncLog()
      let useCase = linked(routes, main: row.main, sync)

      #expect(try await useCase.isBelowMain(row.to) == (row.result == .belowMain), "\(row)")
      #expect(await useCase(row.to) == row.result, "\(row)")

      #expect(routes.privacyLevel == (row.result == .applied ? row.to : .maximum), "\(row)")
      #expect(sync.levels.isEmpty, "\(row)")
    }
  }

  @Test("a linked device's raise is told, whatever it knows of its main device")
  func linkedRaise() async {
    let routes = FakeMediatorRouteRepository(level: .standard)
    let sync = LevelSyncLog()

    #expect(await linked(routes, main: nil, sync)(.maximum) == .applied)

    #expect(sync.levels == ["maximum"])
  }

  @Test("a role that cannot be read lowers nothing and still raises")
  func unreadRole() async {
    let routes = FakeMediatorRouteRepository(level: .tor)
    let useCase = useCase(routes)
    useCase.setRole { throw TestFailure("locked") }

    #expect(await useCase(.standard) == .notChanged)
    #expect(routes.privacyLevel == .tor)
    #expect(await useCase(.maximum) == .applied)
  }

  @Test("a takeover only raises and tells nobody; telling sends the level in force")
  func takeOverAndTell() async {
    let routes = FakeMediatorRouteRepository(level: .tor)
    let sync = LevelSyncLog()
    let useCase = linked(routes, main: nil, sync)

    #expect(await useCase.takeOver(.standard) == .applied)
    #expect(routes.privacyLevel == .tor)
    #expect(await useCase.takeOver(.maximum) == .applied)
    #expect(routes.privacyLevel == .maximum)
    // A raise taken over is announced like any other
    #expect(routes.raisePendingCalls == [true, false])
    #expect(sync.levels.isEmpty)
    await useCase.tellInForce()

    // Said as the level in force, not as a change the person made
    #expect(sync.levels == ["in force maximum"])
  }
}

/// What a linked device's raise, kept by the main device, has to live with.
struct KeptRaiseUseCaseTests {
  private let registration = FakePushRegistrationRepository()

  private func useCase(_ routes: FakeMediatorRouteRepository, _ sync: LevelSyncLog)
    -> SetPrivacyLevelUseCase
  {
    let useCase = SetPrivacyLevelUseCase(routes: routes, push: registration)
    useCase.setSyncRecorder(sync)
    return useCase
  }

  @Test(
    "a level picked on the main device lets a kept raise go before the level moves",
    arguments: [(PrivacyLevel.maximum, PrivacyLevel.standard), (.standard, .maximum)])
  func dropsBeforeItMoves(from: PrivacyLevel, to: PrivacyLevel) async {
    let routes = FakeMediatorRouteRepository(level: from)
    let sync = LevelSyncLog()
    let useCase = useCase(routes, sync)
    let seenBeforeTheMove = OSAllocatedUnfairLock(initialState: 0)
    routes.holdBeforeLevelMoves { seenBeforeTheMove.withLock { $0 = sync.picks } }

    #expect(await useCase(to) == .applied)

    #expect(seenBeforeTheMove.withLock { $0 } == 1)
  }

  @Test("a linked device's lowering drops nothing")
  func linkedLoweringDropsNothing() async {
    let sync = LevelSyncLog()
    let onLinked = useCase(FakeMediatorRouteRepository(level: .maximum), sync)
    onLinked.setRole { .linked(mainLevel: .standard) }

    #expect(await onLinked(.standard) == .applied)

    #expect(sync.picks == 0)
  }

  @Test("a takeover of a level that is only a guess, or not written, is not applied")
  func takeOverNotStored() async {
    let guessed = FakeMediatorRouteRepository(level: .maximum)
    guessed.levelUnread()
    let unwritten = FakeMediatorRouteRepository(level: .standard)
    unwritten.raiseUnstored(true)
    let onUnwritten = useCase(unwritten, LevelSyncLog())

    #expect(await useCase(guessed, LevelSyncLog()).takeOver(.tor) == .notSaved)
    #expect(await onUnwritten.takeOver(.tor) == .notSaved)
    // Again, with the level in force already
    #expect(await onUnwritten.takeOver(.tor) == .notSaved)
    unwritten.raiseUnstored(false)
    #expect(await onUnwritten.takeOver(.tor) == .applied)
  }
}

/// A level nobody could read is nobody's choice, so no linked device is told it.
struct UnreadLevelTellTests {
  @Test("a level that could not be read is told to nobody")
  func unreadToldToNobody() async {
    let routes = FakeMediatorRouteRepository(level: .maximum)
    let useCase = SetPrivacyLevelUseCase(routes: routes, push: FakePushRegistrationRepository())
    let sync = LevelSyncLog()
    useCase.setSyncRecorder(sync)
    routes.levelUnread()

    await useCase.tellInForce()

    #expect(sync.levels.isEmpty)
  }
}

/// A `SyncRecording` that keeps the levels it was told.
private final class LevelSyncLog: SyncRecording {
  private let told = OSAllocatedUnfairLock(initialState: [String]())
  var levels: [String] { told.withLock { $0 } }

  private let picked = OSAllocatedUnfairLock(initialState: 0)
  var picks: Int { picked.withLock { $0 } }

  func levelPicked() async {
    picked.withLock { $0 += 1 }
  }

  func settingsChanged(name: String?, level: String?) async {
    if let level { told.withLock { $0.append(level) } }
  }

  func tellLevel(_ level: String) async {
    told.withLock { $0.append("in force \(level)") }
  }

  func sent(conversationId: String, inner: String, sentAt: Int64?) async {}
  func read(conversationId: String, until: Int64, wireIds: [String]) async {}
  func conversationChanged(_ conversationId: String) async {}
  func conversationChanged(_ conversationId: String, sharingStopped: Bool, unread: Bool?) async {}
  func pictureChanged(conversationId: String?) async {}
  func localDelete(conversationId: String, wireIds: [String]) async {}
  func chatDeleting(conversationId: String) async {}
  func chatDeleted(conversationId: String) async {}
  func memberRemoved(groupId: String, memberDid: String, heard: HeardAction?) async {}
  func groupLeft(groupId: String, erase: Bool, heard: HeardAction?) async {}
  func leaving(groupId: String, erase: Bool, heard: HeardAction?, successor: String?) async {}
  func queuedLeaves() async throws -> [QueuedLeave] { [] }
  func rosterSent(groupId: String, envelope: String) async {}
  func flushChat(_ conversationId: String) async {}
  func flush() async {}
  func flush(mailbox did: String, authenticatedAt: Int64) async {}
}
