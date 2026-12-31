import NyxDomain
import NyxFoundation
import NyxTestSupport
import Testing
import os

@testable import NyxNetwork

/// `MediatorRouteStore`: the main account's route fails closed, turning on is immediate and turning
/// off is stored first. The port of nyx-android's `MediatorRouteStoreTest`.
@Suite(.timeLimit(.minutes(1)))
struct MediatorRouteStoreTests {
  private static let route = MediatorRouteStore.keyPrivacyLevel
  private static let mark = MediatorRouteStore.keyOnionEstablished

  @Test("a choice is the route at once and after the store is opened again")
  func choiceSurvivesReopening() {
    let preferences = FlakyAutoDownloadPreferences()
    let store = MediatorRouteStore(preferences: preferences)
    #expect(store.setLevel(.tor))

    #expect(store.route == .onion)
    #expect(store.isLevelChosen)
    #expect(MediatorRouteStore(preferences: preferences).route == .onion)
  }

  @Test("nothing stored reads as Maximum over Tor and is not a choice")
  func nothingStored() {
    let store = MediatorRouteStore(preferences: FlakyAutoDownloadPreferences())

    #expect(store.privacyLevel == .maximum)
    #expect(store.route == .onion)
    #expect(store.isOn)
    #expect(!store.isLevelChosen)
  }

  @Test("the first choice is stored whatever the level, and a failed write chooses nothing")
  func firstChoice() async {
    for level in PrivacyLevel.allCases {
      let preferences = FlakyAutoDownloadPreferences()
      let store = MediatorRouteStore(preferences: preferences)
      var levels = store.observePrivacyLevel().makeAsyncIterator()
      #expect(await levels.next() == .maximum)

      preferences.writable(false)
      #expect(!store.chooseInitialLevel(level))
      #expect(!store.isLevelChosen)
      #expect(store.privacyLevel == .maximum)

      preferences.writable(true)
      #expect(store.chooseInitialLevel(level))

      #expect(store.isLevelChosen)
      #expect(store.privacyLevel == level)
      #expect(preferences.values[Self.route] == level.rawValue)
      let reopened = MediatorRouteStore(preferences: preferences)
      #expect(reopened.isLevelChosen && reopened.privacyLevel == level, "\(level)")
    }
  }

  @Test("a stored name this build does not know is a chosen Maximum")
  func unknownNameIsChosen() {
    let preferences = FlakyAutoDownloadPreferences()
    preferences.values[Self.route] = "maybe"

    let store = MediatorRouteStore(preferences: preferences)

    #expect(store.privacyLevel == .maximum)
    #expect(store.isLevelChosen)
    // A guess, so nothing of it is told or taken as settled, until a level is stored
    #expect(!store.isLevelKnown)
    #expect(store.setLevel(.standard))
    #expect(store.isLevelKnown)
  }

  @Test("a setting that is no choice is Tor, not the clearnet, for good")
  func failsClosed() {
    let garbled = FlakyAutoDownloadPreferences()
    garbled.values[Self.route] = "maybe"
    let store = MediatorRouteStore(preferences: garbled)
    garbled.values[Self.route] = "standard"

    #expect(store.privacyLevel == .maximum)
  }

  @Test("a setting the Keychain will not hand over yet is Tor until it does, then as stored")
  func lockedAtStart() async {
    let table: [(stored: String?, isTor: Bool)] = [
      (nil, true), ("standard", false), ("tor", true), ("maximum", true),
    ]
    for row in table {
      let preferences = FlakyAutoDownloadPreferences()
      preferences.values[Self.route] = row.stored
      preferences.unreadable(Self.route)
      let store = MediatorRouteStore(preferences: preferences)
      #expect(store.isTor)
      #expect(store.route == .onion)
      #expect(!store.isLevelChosen)
      #expect(!store.isLevelKnown)

      preferences.readable(Self.route)
      var changes = store.observeTorForAll().makeAsyncIterator()
      #expect(await changes.next() == row.isTor)
      #expect(store.isTor == row.isTor)
      #expect(store.isLevelKnown)
      #expect(store.isLevelChosen == (row.stored != nil))
    }
  }

  @Test("an account mark that a locked start could not read is read with the level")
  func markIsReadWithTheLevel() {
    let preferences = FlakyAutoDownloadPreferences()
    preferences.values = [Self.route: "tor", Self.mark: "true"]
    preferences.unreadable(Self.route)
    preferences.unreadable(Self.mark)
    let store = MediatorRouteStore(preferences: preferences)
    #expect(!store.onionEstablished)

    preferences.readable(Self.route)
    preferences.readable(Self.mark)

    #expect(store.isTor)
    #expect(store.onionEstablished)
  }

  @Test("a choice made while the setting could not be read is not read over")
  func choiceBeatsALaterRead() {
    let preferences = FlakyAutoDownloadPreferences()
    preferences.unreadable(Self.route)
    let store = MediatorRouteStore(preferences: preferences)

    #expect(store.setLevel(.tor))
    preferences.readable(Self.route)
    preferences.values[Self.route] = "standard"

    #expect(store.isTor)
  }

  @Test("each level is stored, read back, and gives the flags its consumers read")
  func levelsAndTheirFlags() async {
    for level in PrivacyLevel.allCases {
      let preferences = FlakyAutoDownloadPreferences()
      let store = MediatorRouteStore(preferences: preferences)
      #expect(store.setLevel(level))

      let reopened = MediatorRouteStore(preferences: preferences)
      #expect(reopened.privacyLevel == level)
      #expect(reopened.isTor == level.torForAll)
      #expect(reopened.isOn == level.maxAnonymity)
      var tor = reopened.observeTorForAll().makeAsyncIterator()
      #expect(await tor.next() == level.torForAll)
      var maximum = reopened.observe().makeAsyncIterator()
      #expect(await maximum.next() == level.maxAnonymity)
    }
  }

  @Test("lowering from maximum to Tor takes effect only once it is written, and keeps the route")
  func loweringToTor() {
    let preferences = FlakyAutoDownloadPreferences()
    let store = MediatorRouteStore(preferences: preferences)
    store.setLevel(.maximum)
    preferences.writable(false)

    #expect(!store.setLevel(.tor))
    #expect(store.privacyLevel == .maximum)

    preferences.writable(true)
    #expect(store.setLevel(.tor))
    #expect(store.privacyLevel == .tor)
    #expect(store.isTor)
  }

  @Test("an account mark that cannot be read is not established")
  func unreadableMark() {
    let preferences = FlakyAutoDownloadPreferences()
    preferences.unreadable(Self.mark)

    #expect(!MediatorRouteStore(preferences: preferences).onionEstablished)
  }

  @Test("turning on takes effect when the write fails, and is written with the next accepted AUTH")
  func turningOnIsImmediate() {
    let preferences = FlakyAutoDownloadPreferences()
    let store = MediatorRouteStore.chosen(preferences: preferences)
    preferences.writable(false)

    #expect(!store.setLevel(.tor))
    #expect(store.isTor)

    preferences.writable(true)
    store.setOnionEstablished(true)

    #expect(preferences.values[Self.route] == "tor")
    #expect(MediatorRouteStore(preferences: preferences).isTor)
  }

  @Test("a raise that was not written is written when asked, once the Keychain takes it")
  func storeRaiseWritesIt() {
    let preferences = FlakyAutoDownloadPreferences()
    let store = MediatorRouteStore.chosen(preferences: preferences)
    preferences.writable(false)
    #expect(!store.setLevel(.tor))
    #expect(!store.storeRaise())

    preferences.writable(true)

    #expect(store.storeRaise())
    #expect(preferences.values[Self.route] == "tor")
    #expect(MediatorRouteStore(preferences: preferences).isTor)
  }

  @Test("an accepted AUTH writes nothing of the route when the turning on was stored or Tor is off")
  func acceptedAuthLeavesTheRouteAlone() {
    let stored = FlakyAutoDownloadPreferences()
    let store = MediatorRouteStore(preferences: stored)
    store.setLevel(.tor)
    stored.values[Self.route] = nil
    store.setOnionEstablished(true)
    #expect(stored.values[Self.route] == nil)

    let off = FlakyAutoDownloadPreferences()
    MediatorRouteStore(preferences: off).setOnionEstablished(true)
    #expect(off.values[Self.route] == nil)
  }

  @Test("turning off takes effect only once it is written")
  func turningOffIsStoredFirst() {
    let preferences = FlakyAutoDownloadPreferences()
    let store = MediatorRouteStore(preferences: preferences)
    store.setLevel(.tor)
    preferences.writable(false)

    #expect(!store.setLevel(.standard))
    #expect(store.isTor)

    preferences.writable(true)
    #expect(store.setLevel(.standard))
    #expect(!store.isTor)
    #expect(!MediatorRouteStore(preferences: preferences).isTor)
  }

  @Test("the mark that the mediator accepted the account is kept and can be cleared")
  func establishedMark() {
    let preferences = FlakyAutoDownloadPreferences()
    let store = MediatorRouteStore(preferences: preferences)
    #expect(!store.onionEstablished)

    store.setOnionEstablished(true)
    #expect(MediatorRouteStore(preferences: preferences).onionEstablished)

    store.setOnionEstablished(false)
    #expect(!MediatorRouteStore(preferences: preferences).onionEstablished)
  }

  @Test("the mark is written when it changes or an earlier write failed, and not when it did not")
  func markIsWrittenOnChangeOnly() {
    let preferences = FlakyAutoDownloadPreferences()
    let store = MediatorRouteStore(preferences: preferences)
    store.setOnionEstablished(true)
    #expect(preferences.values[Self.mark] == "true")

    preferences.values[Self.mark] = nil
    store.setOnionEstablished(true)
    #expect(preferences.values[Self.mark] == nil)

    preferences.writable(false)
    store.setOnionEstablished(false)
    preferences.writable(true)
    store.setOnionEstablished(false)
    #expect(preferences.values[Self.mark] == "false")
  }

  @Test("marking the AUTH writes nothing until it is persisted, for a caller that holds a lock")
  func markThenPersist() {
    let preferences = FlakyAutoDownloadPreferences()
    let store = MediatorRouteStore(preferences: preferences)

    #expect(store.markOnionEstablished(true))
    #expect(store.onionEstablished)
    #expect(preferences.values[Self.mark] == nil)

    store.persistOnionEstablished()
    #expect(preferences.values[Self.mark] == "true")
    #expect(!store.markOnionEstablished(true))
  }

  @Test("a device wipe leaves no level chosen and the mark unestablished")
  func wipeResets() async {
    let store = MediatorRouteStore(preferences: FlakyAutoDownloadPreferences())
    store.chooseInitialLevel(.standard)
    store.setOnionEstablished(true)
    var changes = store.observeTorForAll().makeAsyncIterator()
    #expect(await changes.next() == false)

    store.reset()

    #expect(store.route == .onion)
    #expect(!store.isLevelChosen)
    #expect(!store.onionEstablished)
    #expect(await changes.next() == true)
  }

  @Test("the level left through the offer is kept only while the level stays Standard")
  func returnLevel() {
    let changes: [(name: String, change: (MediatorRouteStore) -> Void)] = [
      ("Medium by hand", { _ = $0.setLevel(.tor) }),
      ("Maximum by hand", { _ = $0.setLevel(.maximum) }),
      ("a level chosen at setup", { _ = $0.chooseInitialLevel(.standard) }),
    ]
    for item in changes {
      let preferences = FlakyAutoDownloadPreferences()
      let store = MediatorRouteStore(preferences: preferences)
      #expect(store.setLevel(.standard))
      #expect(store.returnLevel() == nil, "Standard chosen by hand")

      store.rememberReturnLevel(.tor)
      #expect(preferences.values[MediatorRouteStore.keyReturnLevel] == "tor")
      // The same level again is no change
      #expect(store.setLevel(.standard))
      let reopened = MediatorRouteStore(preferences: preferences)
      #expect(reopened.returnLevel() == .tor, "\(item.name)")

      item.change(store)

      #expect(store.returnLevel() == nil, "\(item.name)")
      #expect(preferences.values[MediatorRouteStore.keyReturnLevel] == "", "\(item.name)")
    }
  }

  @Test("the new level and the way back are one write, at the switch and at the way back")
  func oneWrite() {
    let preferences = FlakyAutoDownloadPreferences()
    let store = MediatorRouteStore(preferences: preferences)
    #expect(store.chooseInitialLevel(.tor))
    let before = preferences.writes.count

    #expect(store.setLevel(.standard, leaving: .tor))

    let switched = [
      MediatorRouteStore.keyPrivacyLevel: "standard",
      MediatorRouteStore.keyReturnLevel: "tor",
    ]
    #expect(Array(preferences.writes.dropFirst(before)) == [switched])
    #expect(MediatorRouteStore(preferences: preferences).returnLevel() == .tor)

    #expect(store.setLevel(.tor))

    let back = [
      MediatorRouteStore.keyPrivacyLevel: "tor", MediatorRouteStore.keyReturnLevel: "",
    ]
    #expect(Array(preferences.writes.dropFirst(before + 1)) == [back])
  }

  @Test("the level left is not read while the level is not Standard, nor after a wipe")
  func returnLevelIsRead() {
    let preferences = FlakyAutoDownloadPreferences()
    let store = MediatorRouteStore(preferences: preferences)
    #expect(store.setLevel(.tor))
    store.rememberReturnLevel(.tor)

    #expect(store.returnLevel() == nil)
    store.reset()
    #expect(store.returnLevel() == nil)
  }
}

/// The push decision of the route store: never taken from a level that was not read.
@Suite(.timeLimit(.minutes(1)))
struct MediatorRouteStorePushTests {
  private final class Mirror: PushAllowedMirror {
    private let saved = OSAllocatedUnfairLock<Bool?>(initialState: nil)
    init(_ initial: Bool?) { saved.withLock { $0 = initial } }
    func current() -> Bool? { saved.withLock { $0 } }
    func save(_ allowed: Bool) { saved.withLock { $0 = allowed } }
  }

  @Test("Standard is known only once it was read and chosen")
  func knownDirect() {
    #expect(!MediatorRouteStore(preferences: Self.locked(), pushMirror: Mirror(true)).knownDirect)

    // Nothing chosen yet is read as Maximum, and a locked Keychain says nothing of Standard
    let store = MediatorRouteStore(preferences: FlakyAutoDownloadPreferences())
    #expect(!store.knownDirect)
    #expect(store.chooseInitialLevel(.standard))
    #expect(store.knownDirect)

    for level in [PrivacyLevel.tor, .maximum] {
      #expect(store.setLevel(level))
      #expect(!store.knownDirect, "\(level)")
      #expect(store.setLevel(.standard))
      #expect(store.knownDirect, "\(level)")
    }

    store.reset()
    #expect(!store.knownDirect)
  }

  @Test("a raise that is under way is not Standard any more, and one not stored leaves Standard")
  func raisePending() async {
    let store = MediatorRouteStore(preferences: FlakyAutoDownloadPreferences())
    #expect(store.chooseInitialLevel(.standard))
    let sent = OSAllocatedUnfairLock(initialState: 0)

    store.setRaisePending(true)
    #expect(!store.knownDirect)
    await store.whileDirect { sent.withLock { $0 += 1 } }
    #expect(sent.withLock { $0 } == 0)

    store.setRaisePending(false)
    #expect(store.knownDirect)
    await store.whileDirect { sent.withLock { $0 += 1 } }
    #expect(sent.withLock { $0 } == 1)
  }

  @Test("a raise that starts cancels a request that only Standard allows")
  func raiseCancelsDirect() async {
    let store = MediatorRouteStore(preferences: FlakyAutoDownloadPreferences())
    #expect(store.chooseInitialLevel(.standard))
    let (started, start) = AsyncStream.makeStream(of: Void.self)
    let (release, releasing) = AsyncStream.makeStream(of: Void.self)
    let cancelled = OSAllocatedUnfairLock(initialState: false)
    let send = Task {
      await store.whileDirect {
        start.yield()
        // Ends with the cancel, or with the release below where none came
        for await _ in release { break }
        cancelled.withLock { $0 = Task.isCancelled }
      }
    }
    var starts = started.makeAsyncIterator()
    await starts.next()

    store.setRaisePending(true)
    releasing.finish()
    await send.value

    #expect(cancelled.withLock { $0 })
  }

  private static func locked() -> FlakyAutoDownloadPreferences {
    let preferences = FlakyAutoDownloadPreferences()
    preferences.unreadable(MediatorRouteStore.keyPrivacyLevel)
    return preferences
  }

  @Test("a level that cannot be read keeps the last answer, push allowed")
  func lockedKeepsAllowed() {
    let store = MediatorRouteStore(preferences: Self.locked(), pushMirror: Mirror(true))

    #expect(store.knownPushAllowed == true)
  }

  @Test("a level that cannot be read keeps the last answer, no push")
  func lockedKeepsMaximum() {
    let store = MediatorRouteStore(preferences: Self.locked(), pushMirror: Mirror(false))

    #expect(store.knownPushAllowed == false)
  }

  @Test("a level that cannot be read, with no mirror, decides nothing")
  func lockedWithoutMirror() {
    let store = MediatorRouteStore(preferences: Self.locked(), pushMirror: Mirror(nil))

    #expect(store.knownPushAllowed == nil)
    #expect(store.privacyLevel == .maximum)
  }

  @Test("withdrawn, the level decides nothing on push until a session opens")
  func withdrawnUntilASession() {
    let store = MediatorRouteStore(preferences: FlakyAutoDownloadPreferences())
    #expect(store.chooseInitialLevel(.standard))

    store.withdrawPushDecision()
    #expect(store.knownPushAllowed == nil)

    store.decidePush()
    #expect(store.knownPushAllowed == true)
  }

  @Test("a level read after the phone unlocks replaces a stale mirror in both directions")
  func readReplacesMirror() async {
    for (level, allowed) in [(PrivacyLevel.maximum, false), (.standard, true)] {
      let preferences = FlakyAutoDownloadPreferences()
      preferences.values[MediatorRouteStore.keyPrivacyLevel] = level.rawValue
      preferences.unreadable(MediatorRouteStore.keyPrivacyLevel)
      let mirror = Mirror(!allowed)
      let store = MediatorRouteStore(preferences: preferences, pushMirror: mirror)
      #expect(store.knownPushAllowed == !allowed)

      preferences.readable(MediatorRouteStore.keyPrivacyLevel)

      #expect(store.knownPushAllowed == allowed, "\(level)")
      #expect(mirror.current() == allowed, "\(level)")
    }
  }

  @Test("raising to Maximum clears the mirror at once and lowering from it sets it")
  func changesWriteMirror() {
    let mirror = Mirror(nil)
    let store = MediatorRouteStore(preferences: FlakyAutoDownloadPreferences(), pushMirror: mirror)
    #expect(store.chooseInitialLevel(.standard))
    #expect(mirror.current() == true)

    #expect(store.setLevel(.maximum))
    #expect(mirror.current() == false)
    #expect(store.setLevel(.tor))
    #expect(mirror.current() == true)

    store.reset()
    #expect(mirror.current() == false)
    #expect(store.knownPushAllowed == false)
  }
}
