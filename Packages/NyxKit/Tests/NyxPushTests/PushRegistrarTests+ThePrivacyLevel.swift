import Foundation
import NyxDomain
import NyxFoundation
import NyxProtocol
import NyxPushCore
import NyxTestSupport
import Testing
import os

@testable import NyxPush

/// The tests of `PushRegistrarTests` on the privacy level's push; logout; logs; iOS.
extension PushRegistrarTests {
  // MARK: - The privacy level

  @Test("should signal push coming back once the registration is owed, and no withdrawal")
  func resumedSignals() async throws {
    // Given - a reader of the resumption signal
    let signals = resumedSignal.resumed
    let store = store
    let seen = OSAllocatedUnfairLock(initialState: [Bool]())
    let reader = Task {
      for await _ in signals {
        let owed = store.read().pendingRegister
        seen.withLock { $0.append(owed) }
      }
    }
    defer { reader.cancel() }
    let registrar = registrar()

    // When - push withdrawn
    try await moveLevel(registrar, pushAllowed: false)

    // Then - nothing was signalled
    #expect(resumedSignal.signalCount == 0)

    // When - push allowed again
    try await moveLevel(registrar, pushAllowed: true)
    await registrar.waitForLaunchedSyncs()

    // Then - signalled once, after the state was written
    #expect(resumedSignal.signalCount == 1)
    #expect(await waitUntil { seen.withLock { $0 } == [true] })
  }

  @Test("should send nothing and keep its state while the level has not been read")
  func unresolvedLevelDecidesNothing() async throws {
    // Given - a registration held, a VoIP token, and a level that cannot be read yet
    try registered()
    allowPush(nil)
    let registrar = registrar()
    await registrar.setVoipToken("voip-token")

    // When
    try await registrar.syncOnConnection()

    // Then - no unregister, no register, and the token and keys stay
    #expect(control.sent.isEmpty)
    #expect(store.read().currentKey == .a)
    #expect(!store.read().pendingUnregister)
    #expect(keystore.keys[.a] != nil)
  }

  @Test("should send nothing for a never registered install while the level has not been read")
  func unresolvedLevelRegistersNothing() async throws {
    // Given
    allowPush(nil)
    let registrar = registrar()

    // When
    try await registrar.syncOnConnection()

    // Then
    #expect(control.sent.isEmpty)
  }

  @Test(
    "should unregister everything, then delete the token and both keys, when push is withdrawn")
  func withdrawn() async throws {
    // Given
    try registered()
    keystore.importRaw([UInt8](repeating: 0, count: 32), at: .b)

    // When
    let registrar = registrar()
    try await moveLevel(registrar, pushAllowed: false)
    await registrar.waitForLaunchedSyncs()

    // Then
    let frame = try #require(control.sent.first)
    #expect(control.sent.count == 1)
    #expect(frame.type == Self.pushUnregister)
    #expect(frame.member("platform") == "*")
    #expect(tokenClient.calls == ["delete"])
    #expect(keystore.keys.isEmpty)
    let state = store.read()
    #expect(!state.pendingUnregister)
    #expect(!state.pendingRegister)
    #expect(!state.apnsContacted)
    #expect(!(await tokenClient.isRegistered()))
    #expect(state.token == nil)
  }

  @Test("should send the unregister before any APNs call when push is withdrawn")
  func unregisterBeforeAPNs() async throws {
    // Given
    try registered()
    let tokenClient = tokenClient
    control.onSend { _ in tokenClient.record("unregister") }

    // When
    let registrar = registrar()
    try await moveLevel(registrar, pushAllowed: false)
    await registrar.waitForLaunchedSyncs()

    // Then
    #expect(tokenClient.calls == ["unregister", "delete"])
  }

  @Test("should keep the unregister pending without a connection and still clean up APNs")
  func unregisterPendingWithoutConnection() async throws {
    // Given
    try registered()
    control.listsPushFeature = false
    let registrar = registrar()

    // When
    try await moveLevel(registrar, pushAllowed: false)
    await registrar.waitForLaunchedSyncs()

    // Then
    #expect(control.sent.isEmpty)
    #expect(tokenClient.calls == ["delete"])
    #expect(store.read().pendingUnregister)

    // When - the next connection with push/1
    control.listsPushFeature = true
    try await registrar.syncOnConnection()

    // Then
    #expect(control.sent.count == 1)
    #expect(control.sent.first?.member("platform") == "*")
    #expect(!store.read().pendingUnregister)
  }

  @Test("should keep the unregister pending when it is refused or unanswered")
  func unregisterRefused() async throws {
    let answers: [ControlResult] = [
      .nacked(code: .rateLimited, retryAfterSeconds: 60),
      .nacked(code: .unavailable, retryAfterSeconds: 10),
      .nacked(code: .unavailable, retryAfterSeconds: nil),
      .timedOut,
      .connectionLost,
      .notSent(.socketRefused),
    ]
    for answer in answers {
      // Given
      allowPush(false)
      try store.update { _ in PushState(pendingUnregister: true) }
      control.clearSent()
      control.enqueue(answer)

      // When
      try await registrar().syncOnConnection()

      // Then - one frame, not sent again on this connection, and still pending
      #expect(control.sent.count == 1, "\(answer)")
      #expect(store.read().pendingUnregister, "\(answer)")
      #expect(!store.read().pendingRegister, "\(answer)")
    }
  }

  @Test("should contact no APNs when push is withdrawn before any token was fetched")
  func withdrawnBeforeAnyToken() async throws {
    // When
    let registrar = registrar()
    try await moveLevel(registrar, pushAllowed: false)
    await registrar.waitForLaunchedSyncs()

    // Then
    #expect(tokenClient.calls.isEmpty)
    #expect(control.sent.count == 1)
    #expect(control.sent.first?.member("platform") == "*")
  }

  @Test("should register again when push comes back")
  func registerWhenPushComesBack() async throws {
    // Given
    try markInstallTokenReplaced()

    // When
    let registrar = registrar()
    try await moveLevel(registrar, pushAllowed: true)
    await registrar.waitForLaunchedSyncs()

    // Then
    #expect(control.sentTypes == [Self.pushRegister])
    #expect(store.read().currentKey == .a)
  }

  @Test("should record what is owed before it returns")
  func owedRecordedFirst() async throws {
    // Given - every frame waits, so none is answered before the checks
    let gate = TestGate()
    control.pending = gate
    let registrar = registrar()

    // When
    try await moveLevel(registrar, pushAllowed: false)

    // Then - before any frame was answered
    #expect(store.read().pendingUnregister)
    control.pending = nil
    gate.open()
    await registrar.waitForLaunchedSyncs()
  }

  @Test("should clean up after an unreadable state at the next connection")
  func unreadableStateCleanUp() async throws {
    // Given - the state could not be read, so it reads with an unregister to come; the install
    // registered with APNs before, and the level has no push
    allowPush(false)
    try store.makeDirectory()
    try Data(repeating: 1, count: 40).write(to: store.directory.appending(path: "state"))
    keystore.importRaw([UInt8](repeating: 0, count: 32), at: .a)
    tokenClient.registered = true

    // When
    try await registrar().syncOnConnection()

    // Then
    #expect(control.sent.count == 1)
    #expect(control.sent.first?.member("platform") == "*")
    #expect(tokenClient.calls == ["delete"])
    #expect(keystore.keys.isEmpty)
  }

  @Test("should unregister, then register again, after an unreadable state at a level with push")
  func unreadableStateRegistersAgain() async throws {
    // Given
    try markInstallTokenReplaced()
    try store.makeDirectory()
    try Data(repeating: 1, count: 40).write(to: store.directory.appending(path: "state"))

    // When
    try await registrar().syncOnConnection()

    // Then
    #expect(control.sentTypes == [Self.pushUnregister, Self.pushRegister])
    #expect(!store.read().pendingUnregister)
  }

  // MARK: - The maximum level

  @Test("should register nothing at the maximum level, and leave nothing for the next account")
  func maximumLevel() async throws {
    // Given
    allowPush(false)

    // When
    try await registrar().syncOnConnection()
    #expect(control.sent.isEmpty)
    #expect(tokenClient.calls.isEmpty)
    await registrar().removeRegistration()

    // Then
    #expect(store.read() == PushState())
  }

  @Test(
    "should take a registration off at the maximum level when the level moved before it was told")
  func maximumLevelUnregisters() async throws {
    // Given - registered, and the level moved to maximum before the unregister was owed
    try registered()
    allowPush(false)

    // When
    try await registrar().syncOnConnection()

    // Then
    #expect(control.sent.count == 1)
    #expect(control.sent.first?.member("platform") == "*")
    #expect(tokenClient.calls == ["delete"])
    #expect(store.read().registeredDay == nil)
    #expect(keystore.keys.isEmpty)
  }

  @Test("should send the VoIP token only at a level with push")
  func voipByLevel() async throws {
    for allowed in [true, false] {
      // Given
      try registered()
      allowPush(allowed)
      control.clearSent()

      // When
      await registrar().setVoipToken("voip-token")

      // Then
      let voip = control.sent.filter { $0.member("platform") == "apns-voip" }
      #expect(voip.count == (allowed ? 1 : 0), "push allowed: \(allowed)")
    }
  }

  @Test("should take the rings off at Maximum when nothing else is registered")
  func ringsAloneAtMaximum() async throws {
    // Given - rings alone, as with notifications refused
    try markInstallTokenReplaced()
    try store.update { state in
      var next = state
      next.voip = VoipRegistration(key: .a, token: "voip-token", day: Self.day)
      return next
    }
    keystore.importRaw([UInt8](repeating: 9, count: 32), at: .a)

    // When - the level reads Maximum, and the registrar was not told
    allowPush(false)
    let registrar = registrar()
    await registrar.setVoipToken("voip-token")
    try await registrar.syncOnConnection()

    // Then
    #expect(control.sentTypes == [Self.pushUnregister])
    #expect(control.sent.first?.member("platform") == "*")
    #expect(store.read().voip == nil)
    #expect(keystore.keys.isEmpty)
  }

  @Test("should send no VoIP register that waited behind the withdrawal and was read before it")
  func voipBehindWithdrawal() async throws {
    // Given - a register holding the send lock, and a VoIP token queued behind it
    try registered()
    try store.update { $0.requestingRegister() }
    let answer = TestGate()
    control.pending = answer
    let registrar = registrar()
    let first = Task { try await registrar.syncOnConnection() }
    #expect(await waitUntil { control.sent.count == 1 })
    let voip = Task { await registrar.setVoipToken("voip-token") }
    try await Task.sleep(for: .milliseconds(50))

    // When - the level reaches maximum, the withdrawal is owed, and the lock is released
    try await moveLevel(registrar, pushAllowed: false)
    control.pending = nil
    answer.open()
    try await first.value
    await voip.value
    await registrar.waitForLaunchedSyncs()

    // Then - no VoIP registration followed the withdrawal
    #expect(control.sent.last?.member("platform") == "*")
    #expect(!control.sent.contains { $0.member("platform") == "apns-voip" })
  }

  @Test("should owe the withdrawal of a register that was out when the level lost push")
  func registerInFlightAtMaximum() async throws {
    // Given - the first register waiting for its answer
    let answer = TestGate()
    control.pending = answer
    let registrar = registrar()
    let sync = Task { try await registrar.syncOnConnection() }
    #expect(await waitUntil { control.sent.count == 1 })

    // When - the level moved without the registrar being told, the answer came, and the
    // withdrawal that follows it is not answered
    allowPush(false)
    control.pending = nil
    control.enqueue(.timedOut)
    answer.open()
    try await sync.value

    // Then - the withdrawal stays owed, and goes out at the next connection
    #expect(control.sentTypes == [Self.pushRegister, Self.pushUnregister])
    #expect(store.read().pendingUnregister)
    #expect(!store.read().pendingRegister)
    try await registrar.syncOnConnection()
    #expect(control.sentTypes == [Self.pushRegister, Self.pushUnregister, Self.pushUnregister])
    #expect(control.sent.last?.member("platform") == "*")
    #expect(!store.read().pendingUnregister)
  }

  @Test("should tell the socket once, when the mediator ACKed the withdrawal")
  func withdrawalTold() async throws {
    // Given
    let told = OSAllocatedUnfairLock(initialState: 0)
    let registrar = registrar(withdrawn: { told.withLock { $0 += 1 } })
    try registered()
    control.enqueue(.timedOut)

    // When - the first frame is not answered, then the next connection's is
    try await moveLevel(registrar, pushAllowed: false)
    await registrar.waitForLaunchedSyncs()
    #expect(told.withLock { $0 } == 0)
    try await registrar.syncOnConnection()

    // Then
    #expect(await waitUntil { told.withLock { $0 } == 1 })
  }

  // MARK: - Logout

  @Test(
    "should unregister everything at logout, then delete the token, both keys and the state")
  func logout() async throws {
    // Given
    try registered()
    let tokenClient = tokenClient
    control.onSend { _ in tokenClient.record("unregister") }

    // When
    await registrar().removeRegistration()

    // Then
    #expect(control.sent.count == 1)
    #expect(control.sent.first?.member("platform") == "*")
    #expect(tokenClient.calls == ["unregister", "delete"])
    #expect(keystore.keys.isEmpty)
    #expect(store.read() == PushState())
    #expect(!isFile(store.directory.appending(path: "state")))
  }

  @Test("should clean up at logout whether or not the unregister was answered")
  func logoutUnanswered() async throws {
    // Given
    try registered()
    control.pending = TestGate()
    let registrar = registrar()

    // When - the unregister waits past the logout's wait
    let logout = Task { await registrar.removeRegistration() }
    #expect(await waitUntil { control.sent.count == 1 && clock.sleeperCount == 1 })
    clock.advance(by: PushRegistrar.logoutUnregisterWait)
    await logout.value

    // Then
    #expect(tokenClient.calls == ["delete"])
    #expect(keystore.keys.isEmpty)
    #expect(store.read() == PushState())
  }

  @Test("should clean up at logout without a connection")
  func logoutWithoutConnection() async throws {
    // Given
    try registered()
    control.listsPushFeature = false

    // When
    await registrar().removeRegistration()

    // Then
    #expect(control.sent.isEmpty)
    #expect(tokenClient.calls == ["delete"])
    #expect(store.read() == PushState())
  }

  @Test("should contact no APNs at logout when no token was ever fetched")
  func logoutWithoutToken() async throws {
    await registrar().removeRegistration()

    #expect(tokenClient.calls.isEmpty)
  }

  @Test(
    "should keep the token deletion owed when it fails at logout, and make it first at the next sync"
  )
  func logoutDeletionOwed() async throws {
    // Given - registered, and APNs out of reach at the logout
    try registered()
    tokenClient.deleteFailure = TestFailure("APNs unavailable")
    let registrar = registrar()

    // When
    await registrar.removeRegistration()

    // Then - the account's state is gone, both keys too, and the deletion is owed
    #expect(tokenClient.calls == ["delete"])
    #expect(store.read() == PushState.loggedOutCleanUpOwed)
    #expect(keystore.keys.isEmpty)

    // When - the next account's first connection, push allowed as by default
    tokenClient.deleteFailure = nil
    try await registrar.syncOnConnection()

    // Then - the token goes before anything is registered, and the registration carries a token
    // fetched after it
    #expect(tokenClient.calls == ["delete", "delete", "fetch"])
    #expect(control.sentTypes == [Self.pushUnregister, Self.pushRegister])
    #expect(control.sent.last?.member("token") == "token-1")
    #expect(!store.read().pendingLogoutCleanUp)
  }

  @Test("should register nothing while the token deletion the logout owes keeps failing")
  func logoutDeletionKeepsFailing() async throws {
    // Given - a logout that could not delete the token
    try registered()
    tokenClient.deleteFailure = TestFailure("APNs unavailable")
    let registrar = registrar()
    await registrar.removeRegistration()
    control.clearSent()

    // When - the next account's connections, APNs still out of reach
    try await registrar.syncOnConnection()
    try await registrar.syncOnConnection()

    // Then - no registration could carry the old token, and each connection tried the deletion
    #expect(control.sent.isEmpty)
    #expect(tokenClient.calls == ["delete", "delete", "delete"])
    #expect(store.read().pendingLogoutCleanUp)
  }

  @Test("should not let a sync that waited behind the logout register afterwards")
  func syncBehindLogout() async throws {
    // Given - a registration waiting for its answer, and a second sync queued behind it
    try registered()
    try store.update { $0.requestingRegister() }
    let answer = TestGate()
    control.pending = answer
    let registrar = registrar()
    let first = Task { try await registrar.syncOnConnection() }
    #expect(await waitUntil { control.sent.count == 1 })
    let second = Task { try await registrar.syncOnConnection() }
    #expect(await waitUntil { registrar.startedSyncCount == 2 })

    // When - the user logs out, and the registration is answered
    let logout = Task { await registrar.removeRegistration() }
    #expect(await waitUntil { registrar.currentEpoch == 1 })
    control.pending = nil
    answer.open()
    try await first.value
    try await second.value
    await logout.value

    // Then - the register, the logout's unregister, and nothing after it
    #expect(control.sentTypes == [Self.pushRegister, Self.pushUnregister])
    #expect(store.read() == PushState())
  }

  @Test("should stop a running sync at its next frame once a logout came")
  func runningSyncStopsAtLogout() async throws {
    // Given - a registration waiting for its answer, and a new token that would owe another
    let answer = TestGate()
    control.pending = answer
    let registrar = registrar()
    let sync = Task { try await registrar.syncOnConnection() }
    #expect(await waitUntil { control.sent.count == 1 })
    tokenClient.current = "token-new"
    PushWakeHandler(store: store, keys: keys).onNewToken("token-new")

    // When - the user logs out, and then the registration is answered
    let logout = Task { await registrar.removeRegistration() }
    #expect(await waitUntil { registrar.currentEpoch == 1 })
    control.pending = nil
    answer.open()
    try await sync.value
    await logout.value

    // Then - no second registration after the logout, only its unregister
    #expect(control.sentTypes == [Self.pushRegister, Self.pushUnregister])
    #expect(store.read() == PushState())
  }

  @Test("should owe the clean-up before the first network call of a logout")
  func logoutKilledHalfway() async throws {
    // Given - a registration waiting for its answer, which comes once the logout has begun
    try registered()
    try store.update { $0.requestingRegister() }
    let answer = TestGate()
    control.pending = answer
    let registrar = registrar()
    let sync = Task { try await registrar.syncOnConnection() }
    #expect(await waitUntil { control.sent.count == 1 })
    let atUnregister = OSAllocatedUnfairLock<PushState?>(initialState: nil)
    control.onSend { [store] _ in atUnregister.withLock { $0 = store.read() } }

    // When
    let logout = Task { await registrar.removeRegistration() }
    #expect(await waitUntil { store.read().pendingLogoutCleanUp })
    control.pending = nil
    answer.open()
    try await sync.value
    await logout.value

    // Then - an app killed at the unregister leaves no registration
    #expect(atUnregister.withLock { $0 } == .loggedOutCleanUpOwed)
  }

  @Test("should register the next account only after the removal of the last one has ended")
  func nextAccountWaitsForTheRemoval() async throws {
    // Given - a logout whose unregister is not answered yet
    try registered()
    let answer = TestGate()
    control.pending = answer
    let registrar = registrar()
    let logout = Task { await registrar.removeRegistration() }
    #expect(await waitUntil { control.sent.count == 1 })

    // When - the next account connects meanwhile
    let sync = Task { try await registrar.syncOnConnection() }
    try await Task.sleep(for: .milliseconds(50))
    #expect(tokenClient.calls.isEmpty)
    control.pending = nil
    answer.open()
    await logout.value
    try await sync.value

    // Then
    #expect(control.sentTypes == [Self.pushUnregister, Self.pushRegister])
    #expect(store.read().registeredDay == Self.day)
    #expect(keystore.keys.count == 1)
  }

  @Test("should register nothing for an account that logs out while its sync waits")
  func logoutWhileTheSyncWaits() async throws {
    // Given - the next account's sync, waiting for the removal of the last one
    try registered()
    let answer = TestGate()
    control.pending = answer
    let registrar = registrar()
    let first = Task { await registrar.removeRegistration() }
    #expect(await waitUntil { control.sent.count == 1 })
    let sync = Task { try await registrar.syncOnConnection() }
    try await Task.sleep(for: .milliseconds(50))

    // When - that account logs out too
    let second = Task { await registrar.removeRegistration() }
    #expect(await waitUntil { registrar.currentEpoch == 2 })
    control.pending = nil
    answer.open()
    await first.value
    await second.value
    try await sync.value

    // Then
    #expect(control.sentTypes == [Self.pushUnregister, Self.pushUnregister])
    #expect(store.read() == PushState())
    #expect(keystore.keys.isEmpty)
  }

  // MARK: - Logs

  @Test("should log neither the token nor the device push key")
  func noSecretsLogged() async throws {
    // Given
    control.enqueue(.nacked(code: .forbidden, retryAfterSeconds: nil))

    // When
    let registrar = registrar()
    try await registrar.syncOnConnection()
    try await moveLevel(registrar, pushAllowed: false)
    await registrar.waitForLaunchedSyncs()
    await registrar.removeRegistration()

    // Then
    let secrets =
      control.sent.flatMap { [$0.member("token"), $0.member("push_key")] }.filter { !$0.isEmpty }
      + ["token-1", "token-2"]
    let logged = sink.messages.joined(separator: "\n")
    #expect(!sink.messages.isEmpty)
    for secret in secrets {
      #expect(!logged.contains(secret), "logged a secret")
    }
  }

  // MARK: - iOS

  @Test("should hand back a cancellation of the sync, and log nothing for it")
  func syncCancelled() async throws {
    // Given - a registration waiting for its answer
    control.pending = TestGate()
    let registrar = registrar()
    let sync = Task { try await registrar.syncOnConnection() }
    #expect(await waitUntil { control.sent.count == 1 })

    // When
    sync.cancel()

    // Then - the cancellation reaches the caller, and the registration stays owed
    await #expect(throws: CancellationError.self) { try await sync.value }
    #expect(sink.messages(at: .warning).isEmpty)
    #expect(store.read().pendingRegister)
    #expect(store.read().currentKey == nil)
  }

  @Test(
    "should hand back a cancellation of the owed token deletion while it waits for a token fetch")
  func owedDeletionCancelledBehindFetch() async throws {
    // Given - the deletion a logout left owed, and a token fetch APNs does not answer, which
    // holds PushTokens' lock
    try registered()
    try store.update { state in
      var next = state
      next.pendingLogoutCleanUp = true
      return next
    }
    let fetchGate = TestGate()
    tokenClient.fetchGate = fetchGate
    let tokens = tokens
    let fetch = Task { try await tokens.tokenForRegistration() }
    #expect(await waitUntil { tokenClient.calls == ["fetch"] })
    let registrar = registrar()
    let sync = Task { try await registrar.syncOnConnection() }
    // The sync's first suspension is its wait for PushTokens' lock.
    #expect(await waitUntil { registrar.startedSyncCount == 1 })

    // When
    sync.cancel()

    // Then - the cancellation reaches the caller, not a failed deletion, and the deletion stays
    // owed, made by nothing and logged by nothing
    await #expect(throws: CancellationError.self) { try await sync.value }
    #expect(sink.messages(at: .warning).isEmpty)
    #expect(store.read().pendingLogoutCleanUp)
    #expect(tokenClient.calls == ["fetch"])
    #expect(keystore.keys.count == 1)
    #expect(control.sent.isEmpty)
    fetchGate.open()
    _ = try await fetch.value
  }

  @Test("should finish a logout whose caller was cancelled")
  func logoutCancelledCaller() async throws {
    // Given - registered, and the logout's caller cancelled before it starts
    try registered()
    let registrar = registrar()
    let logout = Task {
      withUnsafeCurrentTask { $0?.cancel() }
      await registrar.removeRegistration()
    }

    // When
    await logout.value

    // Then - the unregister and the clean-up still ran
    #expect(control.sentTypes == [Self.pushUnregister])
    #expect(tokenClient.calls == ["delete"])
    #expect(store.read() == PushState())
  }

  @Test(
    "should leave a token refused again with the same APNs token owed, without a second frame")
  func refusedTokenHandedBack() async throws {
    for code in [NackCode.forbidden, .invalid] {
      // Given - APNs hands the install the same token again, as it does more often than not
      control.clearSent()
      tokenClient.clearCalls()
      try registered()
      try store.update { $0.requestingRegister() }
      control.enqueue(.nacked(code: code, retryAfterSeconds: nil))

      // When
      try await registrar().syncOnConnection()

      // Then - one replacement, and no frame for the token it handed back
      #expect(tokenClient.calls == ["fetch", "delete", "fetch"], "\(code)")
      #expect(control.sent.map { $0.member("token") } == ["token-1"], "\(code)")
      #expect(await tokenClient.isRegistered(), "\(code)")
      #expect(store.read().pendingRegister, "\(code)")
      #expect(store.read().currentKey == .a, "\(code)")
    }
  }

  @Test("should not replace a token APNs handed back after a refusal again until a logout")
  func handedBackTokenNotReplacedAgain() async throws {
    // Given - a refusal whose replacement handed back the same token
    try registered()
    try store.update { $0.requestingRegister() }
    control.enqueue(.nacked(code: .forbidden, retryAfterSeconds: nil))
    let registrar = registrar()
    try await registrar.syncOnConnection()
    tokenClient.clearCalls()
    control.clearSent()

    // When - the next connections are refused that token too
    control.enqueue(.nacked(code: .forbidden, retryAfterSeconds: nil))
    control.enqueue(.nacked(code: .invalid, retryAfterSeconds: nil))
    try await registrar.syncOnConnection()
    try await registrar.syncOnConnection()

    // Then - one frame each, the install left registered with APNs, the registration owed
    #expect(tokenClient.calls == ["fetch", "fetch"])
    #expect(control.sent.map { $0.member("token") } == ["token-1", "token-1"])
    #expect(store.read().pendingRegister)

    // When - a logout, then the next account's first connection is refused that token
    await registrar.removeRegistration()
    tokenClient.clearCalls()
    control.clearSent()
    control.enqueue(.nacked(code: .forbidden, retryAfterSeconds: nil))
    try await registrar.syncOnConnection()

    // Then - the token is replaced once more
    #expect(tokenClient.calls == ["fetch", "delete", "fetch"])
    #expect(control.sent.count == 1)
    #expect(store.read().pendingRegister)
  }

  @Test("should finish a logout while a token fetch hangs, leaving the token's deletion owed")
  func logoutBehindHungFetch() async throws {
    // Given - a refresh whose token fetch APNs never answers, holding the sync and the token
    try registered()
    today = Self.day + 7
    tokenClient.fetchGate = TestGate()
    let registrar = registrar()
    let sync = Task { try await registrar.syncOnConnection() }
    #expect(await waitUntil { tokenClient.calls == ["fetch"] })

    // When - the user logs out, and the logout's one wait runs out
    let ended = OSAllocatedUnfairLock(initialState: false)
    let logout = Task {
      await registrar.removeRegistration()
      ended.withLock { $0 = true }
    }
    #expect(await waitUntil { clock.sleeperCount == 1 })
    clock.advance(by: PushRegistrar.logoutUnregisterWait)

    // Then - it does not wait a second time for the token
    #expect(await waitUntil { ended.withLock { $0 } })
    clock.advance(by: PushRegistrar.logoutUnregisterWait)
    await logout.value

    // Then - the logout ended: nothing sent, both keys gone, and the token's deletion owed
    #expect(control.sent.isEmpty)
    #expect(tokenClient.calls == ["fetch"])
    #expect(keystore.keys.isEmpty)
    #expect(store.read() == PushState.loggedOutCleanUpOwed)
    #expect(sink.messages(at: .warning).contains("APNs token not deleted at logout in time"))
    sync.cancel()
    await #expect(throws: CancellationError.self) { try await sync.value }
  }

  @Test("should make no key for a token APNs hands over after the logout")
  func tokenAfterLogout() async throws {
    // Given - a refresh whose token fetch is still out as the logout's wait runs out
    try registered()
    today = Self.day + 7
    let fetchGate = TestGate()
    tokenClient.fetchGate = fetchGate
    let registrar = registrar()
    let sync = Task { try await registrar.syncOnConnection() }
    #expect(await waitUntil { tokenClient.calls == ["fetch"] })
    let logout = Task { await registrar.removeRegistration() }
    #expect(await waitUntil { clock.sleeperCount == 1 })
    clock.advance(by: PushRegistrar.logoutUnregisterWait)
    await logout.value

    // When - APNs answers the fetch for the account that is gone
    fetchGate.open()
    try await sync.value

    // Then
    #expect(control.sent.isEmpty)
    #expect(keystore.keys.isEmpty)
  }

  @MainActor
  @Test("should unregister once a token fetch APNs does not answer runs out, when withdrawn")
  func withdrawnBehindUnansweredFetch() async throws {
    // Given - allowed, with the registration waiting for a token APNs never hands over
    try markInstallTokenReplaced()
    let registration = FakeRemoteNotificationRegistration()
    let tokenClock = TestClock()
    let apns = APNsTokenClient(
      registration: registration, onNewToken: { _ in }, log: sink.log(.push), clock: tokenClock)
    let registrar = registrar(tokens: PushTokens(client: apns, store: store))
    allowPush(true)
    try await registrar.pushAllowanceChanged(to: true)
    #expect(
      await waitUntil {
        apns.waiterCount == 1 && tokenClock.sleeperCount == 1 && registration.registerCalls == 1
      })

    // When - withdrawn
    allowPush(false)
    try await registrar.pushAllowanceChanged(to: false)
    #expect(await waitUntil { registrar.startedSyncCount == 2 })

    // Then - nothing goes out while the fetch waits
    #expect(control.sent.isEmpty)

    // When - the fetch's wait runs out
    tokenClock.advance(by: APNsTokenClient.tokenWait)
    await registrar.waitForLaunchedSyncs()

    // Then - the unregister went out, and the install was unregistered from APNs
    #expect(control.sentTypes == [Self.pushUnregister])
    #expect(control.sent.first?.member("platform") == "*")
    #expect(registration.unregisterCalls == 1)
    #expect(!registration.isRegisteredForRemoteNotifications)
    #expect(!store.read().pendingUnregister)
  }

  @Test("should register the day of the wall clock, rounded toward zero")
  func epochDay() {
    #expect(PushRegistrar.epochDay(millis: 0) == 0)
    #expect(PushRegistrar.epochDay(millis: 86_399_999) == 0)
    #expect(PushRegistrar.epochDay(millis: 86_400_000) == 1)
    #expect(PushRegistrar.epochDay(millis: 1_759_622_400_000) == Self.day)
    #expect(PushRegistrar.epochDay(millis: -1) == 0)
  }

  @Test(
    "should take a registration whose refresh day overflows as due, as Kotlin's empty range does")
  func refreshDayOverflow() async throws {
    // Given - a day so late that seven more wrap around
    try registered(day: Int64.max - 1)
    today = Int64.max - 1

    // When
    try await registrar().syncOnConnection()

    // Then - every registration of that day is due again at once, so the sync stops at its bound
    // of frames, with no trap
    #expect(control.sent.count == PushRegistrar.maxFramesPerSync)
    #expect(Set(control.sentTypes) == [Self.pushRegister])
  }
}
