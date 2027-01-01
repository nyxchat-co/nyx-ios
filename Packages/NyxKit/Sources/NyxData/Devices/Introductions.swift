import Foundation
import NyxDomain
import NyxFoundation
import NyxProtocol
import os

/// Whether a contact can know this linked device yet (navia's `docs/protocol.md`, 7.6 and 7.7).
/// Below Maximum the main device sends a contact the list that names it only behind a frame of its
/// own, behind a live message of that contact, or when this device asks for the chat (`announce`).
/// An `init` or a call sent before that is dropped and has woken the contact for nothing, so none
/// goes until the pair has been heard from or the chat was announced. On the main device, at
/// Maximum and between our own devices nothing waits.
///
/// A chat that speaks from a mailbox below Maximum asks nothing: the ask would tie the mailbox to
/// the account.
///
/// What was announced and what waits for it is held in memory only; the lock and the erase clear
/// it. A message that waits is in the database, and every connect brings its pair back here
/// (`resume`). nyx-android's `Introductions`.
public final class Introductions: AppLockCleanup {
  /// How long a call waits for the main device to announce its chat.
  public static let callWait: Duration = .seconds(3)
  static let firstPause: Duration = .seconds(30)
  static let lastPause: Duration = .seconds(15 * 60)

  private struct Waiting: Sendable {
    let pair: RatchetPair
    let then: @Sendable () async throws -> Void
  }

  private struct State: Sendable {
    /// Moved by a lock: an answer to an ask made before it records and runs nothing.
    var generation = 0
    /// By chat the main device has answered for, the roots of the contacts it could not tell yet.
    var announced: [CodeUnitKey: Set<CodeUnitKey>] = [:]
    /// By chat, what runs for each pair once its contact can know this device.
    var waiting: [CodeUnitKey: [Waiting]] = [:]
    /// The chats an `introduce` is asking for.
    var asking: Set<CodeUnitKey> = []
    /// The pause before a chat is asked for again by itself, and the wait for it.
    var pauses: [CodeUnitKey: Duration] = [:]
    var retries: [CodeUnitKey: Task<Void, Never>] = [:]
  }

  private let directory: DeviceDirectory
  private let requests: @Sendable () -> any MainDeviceAsking
  private let atMaximum: @Sendable () async throws -> Bool
  private let heard: @Sendable (_ ourDid: String, _ peerDid: String) async throws -> Bool
  private let chatOf: @Sendable (_ ourDid: String, _ peerRoot: String) async throws -> String?
  private let changed: @Sendable (_ conversationId: String) async throws -> Void
  private let offMain: @Sendable (_ ourDid: String) async -> Bool
  private let sleeper: any Clock<Duration>
  private let state = OSAllocatedUnfairLock(initialState: State())
  private let log = NyxLog(.chat)

  /// - Parameters:
  ///   - heard: whether a frame of `peerDid` to `ourDid` was ever taken.
  ///   - changed: has what waits in a chat read again: its pairs are known now.
  ///   - offMain: whether the chat we speak in from `ourDid` is on a mailbox, that DID or its
  ///     root. One that cannot be told is.
  ///   - sleeper: what the pause before an ask is made again waits on.
  public init(
    directory: DeviceDirectory,
    requests: @escaping @Sendable () -> any MainDeviceAsking,
    atMaximum: @escaping @Sendable () async throws -> Bool,
    heard: @escaping @Sendable (String, String) async throws -> Bool,
    chatOf: @escaping @Sendable (String, String) async throws -> String?,
    changed: @escaping @Sendable (String) async throws -> Void,
    offMain: @escaping @Sendable (String) async -> Bool = { _ in false },
    sleeper: any Clock<Duration> = ContinuousClock()
  ) {
    self.directory = directory
    self.requests = requests
    self.atMaximum = atMaximum
    self.heard = heard
    self.chatOf = chatOf
    self.changed = changed
    self.offMain = offMain
    self.sleeper = sleeper
  }

  /// The DID this device speaks as for `ourRoot`, or nil where it has none.
  public func wireOf(_ ourRoot: String) async throws -> String? {
    try await directory.speakingDid(ourRoot)
  }

  /// Whether `peerDid` can know our `ourDid`: a frame to it, and a call, would be taken.
  public func isKnown(ourDid: String, peerDid: String) async throws -> Bool {
    if try await nothingWaits() { return true }
    let peerRoot = try await directory.rootOf(peerDid)
    if KotlinText.equals(peerRoot, try await directory.rootOf(ourDid)) { return true }
    // A contact that knows us has told its other devices
    if try await heard(ourDid, peerDid) { return true }
    if !KotlinText.equals(peerRoot, peerDid), try await heard(ourDid, peerRoot) { return true }
    // A pair of no chat has nothing to ask for
    guard let conversationId = try await chatOf(ourDid, peerRoot) else { return true }
    guard let owed = state.withLock({ $0.announced[CodeUnitKey(conversationId)] }) else {
      return false
    }
    return !owed.contains(CodeUnitKey(peerRoot))
  }

  /// `isKnown` for a contact of ours under our `ourRoot`, as a stored message names us.
  public func knownFrom(ourRoot: String, peerDid: String) async throws -> Bool {
    try await isKnown(ourDid: try await wireOf(ourRoot) ?? ourRoot, peerDid: peerDid)
  }

  /// Asks the main device to announce the chat `conversationId`, and waits up to `wait`. True once
  /// all its contacts can know this device; an answer that comes later counts all the same, and
  /// runs what waits for it.
  @discardableResult
  public func ensure(_ conversationId: String, wait: Duration = RootRequests.timeout) async
    -> Bool
  {
    let chat = CodeUnitKey(conversationId)
    do {
      if try await nothingWaits() {
        await release(chat, owed: [])
        return true
      }
      let (done, asked) = state.withLock { ($0.announced[chat]?.isEmpty == true, $0.generation) }
      if done { return true }
      let reply = await requests().askOnce(
        Ask.announce, args: JSONObject(["conv": .string(conversationId)]), timeout: wait,
        later: { [weak self] late in
          await self?.late(conversationId, late, asked: asked)
        })
      return try await take(conversationId, reply, asked: asked)
    } catch {
      // The type only: the message of a failure can carry identifiers.
      log.warning("A chat was not announced (\(errorTypeName(error)))")
      return false
    }
  }

  /// `ensure` for a chat we speak in from `ourDid`. One that is on a mailbox below Maximum asks
  /// nothing and is false: nobody there is to be waited for.
  @discardableResult
  public func ensure(from ourDid: String, _ conversationId: String, wait: Duration) async -> Bool {
    do {
      if try await !nothingWaits(), await offMain(ourDid) { return false }
    } catch {
      log.warning("A chat was not announced (\(errorTypeName(error)))")
      return false
    }
    return await ensure(conversationId, wait: wait)
  }

  /// Has the main device announce this device to `members` of the group `conversationId`, which we
  /// are in under `ourRoot`, where one cannot know it yet. False when none of them can after that:
  /// a member still owed does not hold a call back from the others.
  public func tellMembers(
    _ members: [String], of conversationId: String, ourRoot: String, wait: Duration
  ) async -> Bool {
    do {
      var unknown = false
      for member in members where try await !knownFrom(ourRoot: ourRoot, peerDid: member) {
        unknown = true
        break
      }
      if !unknown { return true }
      guard let ours = try await wireOf(ourRoot) else { return false }
      if await ensure(from: ours, conversationId, wait: wait) { return true }
      for member in members where try await knownFrom(ourRoot: ourRoot, peerDid: member) {
        return true
      }
    } catch {
      log.warning("Whether a group knows this device was not read (\(errorTypeName(error)))")
    }
    return false
  }

  /// The main device's `done` for a chat that no ask waits for any more, as one made before a lock
  /// or by a process that is gone: it counts all the same.
  public func announced(_ conversationId: String, result: JSONObject) async {
    let asked = state.withLock { $0.generation }
    await late(conversationId, .done(result), asked: asked)
  }

  /// Runs `then` now where `peerDid` can know our `ourDid`, else once the main device has announced
  /// their chat.
  public func whenKnown(
    ourDid: String, peerDid: String, then: @escaping @Sendable () async throws -> Void
  ) async {
    do {
      if try await isKnown(ourDid: ourDid, peerDid: peerDid) { return try await then() }
    } catch {
      log.warning("Whether a contact knows this device was not read (\(errorTypeName(error)))")
      return
    }
    introduce(ourDid: ourDid, peerDid: peerDid, then: then)
  }

  /// Runs `then` once `peerDid` can know our `ourDid`, and asks for its chat, one ask for all its
  /// pairs. From a chat on a mailbox nothing is asked and `then` does not run: what waits is
  /// brought back at a later connect (`resume`).
  public func introduce(
    ourDid: String, peerDid: String, then: @escaping @Sendable () async throws -> Void
  ) {
    let started = state.withLock { $0.generation }
    later { [self] in
      let peerRoot = try await directory.rootOf(peerDid)
      guard let conversationId = try await chatOf(ourDid, peerRoot) else { return try await then() }
      if await offMain(ourDid) { return }
      let chat = CodeUnitKey(conversationId)
      let pair = RatchetPair(ourDid: ourDid, peerDid: peerDid)
      // Nil: announced for this contact already. False: an ask for the chat is on its way
      let ask: Bool? = state.withLock { state in
        guard state.generation == started else { return false }
        if let owed = state.announced[chat], !owed.contains(CodeUnitKey(peerRoot)) { return nil }
        var of = state.waiting[chat] ?? []
        of.removeAll { $0.pair == pair }
        of.append(Waiting(pair: pair, then: then))
        state.waiting[chat] = of
        return state.asking.insert(chat).inserted
      }
      guard let ask else { return try await then() }
      if !ask { return }
      await ensure(conversationId)
      state.withLock { _ = $0.asking.remove(chat) }
    }
  }

  /// For a pair that holds an unsent message and has no session, at a connect: `then` now where its
  /// contact can know this device, else after the chat is announced. A pair of no chat, as of a
  /// member who left, is not resumed, and the main device resumes nothing.
  public func resume(
    ourDid: String, peerDid: String, then: @escaping @Sendable () async throws -> Void
  ) async throws {
    if try await directory.isMain() { return }
    let peerRoot = try await directory.rootOf(peerDid)
    if !KotlinText.equals(peerRoot, try await directory.rootOf(ourDid)),
      try await chatOf(ourDid, peerRoot) == nil
    {
      return
    }
    if try await isKnown(ourDid: ourDid, peerDid: peerDid) { return try await then() }
    introduce(ourDid: ourDid, peerDid: peerDid, then: then)
  }

  /// The lock and the erase: nothing is remembered, and no wait goes on.
  public func forget() {
    let retries = state.withLock { state in
      let retries = Array(state.retries.values)
      state = State(generation: state.generation + 1)
      return retries
    }
    for retry in retries { retry.cancel() }
  }

  @MainActor public func onLocked() { forget() }

  /// How many pairs wait for their chat to be announced, for the tests.
  var waitingCount: Int { state.withLock { $0.waiting.values.reduce(0) { $0 + $1.count } } }

  private func nothingWaits() async throws -> Bool {
    if try await atMaximum() { return true }
    return try await directory.isMain()
  }

  private func late(_ conversationId: String, _ reply: RootRequests.Reply, asked: Int) async {
    do {
      _ = try await take(conversationId, reply, asked: asked)
    } catch {
      log.warning("A late announcement was not applied (\(errorTypeName(error)))")
    }
  }

  /// What the answer `reply` to an ask of generation `asked` says of the chat; true when all its
  /// contacts can know this device.
  private func take(_ conversationId: String, _ reply: RootRequests.Reply, asked: Int)
    async throws -> Bool
  {
    let chat = CodeUnitKey(conversationId)
    switch reply {
    case .done(let result):
      return try await told(conversationId, owed: try await owedRoots(result), asked: asked)
    // A main device on 1.0 or 1.0.2 has announced at linking, by its own rule
    case .failed(let error) where KotlinText.equals(error, RootRequests.errorUnsupported):
      return try await told(conversationId, owed: [], asked: asked)
    // The next connect asks again, by which time the level of the main device may be here
    case .failed(let error) where KotlinText.equals(error, RootRequests.errorMainOnly):
      return false
    // An ask that lay long is answered: the main device is there now, and what waits is asked for at
    // once
    case .lapsed:
      if state.withLock({ $0.generation == asked && $0.waiting[chat] != nil }) {
        later { [self] in await ensure(conversationId) }
      }
      return false
    // A young ask refused as stale says that the clocks differ, and the next goes by the time the
    // answer told. The main device can also have taken the ask and gone before its answer: asked
    // again, which sends anew once the ask is old
    case .failed, .timedOut:
      again(conversationId, asked: asked)
      return false
    case .noMainDevice:
      return false
    }
  }

  /// A contact is owed only where its own DID is named: a device of theirs learns the list from it.
  private func owedRoots(_ result: JSONObject) async throws -> Set<CodeUnitKey> {
    guard let owed = result.optJSONArray(RootRequests.fieldOwed) else { return [] }
    var roots: Set<CodeUnitKey> = []
    for index in 0..<owed.count {
      guard let did = owed.optNonEmptyString(index) else { continue }
      if KotlinText.equals(try await directory.rootOf(did), did) { roots.insert(CodeUnitKey(did)) }
    }
    return roots
  }

  private func told(_ conversationId: String, owed: Set<CodeUnitKey>, asked: Int) async throws
    -> Bool
  {
    let chat = CodeUnitKey(conversationId)
    let current = state.withLock { state in
      guard state.generation == asked else { return false }
      state.announced[chat] = owed
      if owed.isEmpty { state.pauses[chat] = nil }
      return true
    }
    if !current { return false }
    await release(chat, owed: owed)
    try await changed(conversationId)
    if !owed.isEmpty { again(conversationId, asked: asked) }
    return owed.isEmpty
  }

  /// Runs what waits in the chat for a contact not among `owed`.
  private func release(_ chat: CodeUnitKey, owed: Set<CodeUnitKey>) async {
    guard let pairs = state.withLock({ $0.waiting[chat]?.map(\.pair) }) else { return }
    var found: Set<RatchetPair> = []
    for pair in pairs {
      // A contact whose root cannot be read stays waiting
      guard let root = try? await directory.rootOf(pair.peerDid) else { continue }
      if !owed.contains(CodeUnitKey(root)) { found.insert(pair) }
    }
    let ready = found
    let run = state.withLock { state in
      let of = state.waiting[chat] ?? []
      let run = of.filter { ready.contains($0.pair) }
      let rest = of.filter { !ready.contains($0.pair) }
      state.waiting[chat] = rest.isEmpty ? nil : rest
      return run
    }
    for one in run { later(one.then) }
  }

  /// Asks for the chat again after a pause that grows, while something waits in it.
  private func again(_ conversationId: String, asked: Int) {
    let chat = CodeUnitKey(conversationId)
    state.withLock { state in
      guard state.generation == asked, state.waiting[chat] != nil, state.retries[chat] == nil else {
        return
      }
      let pause = state.pauses[chat] ?? Self.firstPause
      state.pauses[chat] = min(pause * 2, Self.lastPause)
      state.retries[chat] = Task { [self] in
        do { try await sleeper.sleep(for: pause) } catch { return }
        let waits = self.state.withLock { state in
          guard state.generation == asked else { return false }
          state.retries[chat] = nil
          return state.waiting[chat] != nil
        }
        if waits { await ensure(conversationId) }
      }
    }
  }

  /// In a task of its own; after a lock it ends quietly.
  private func later(_ block: @escaping @Sendable () async throws -> Void) {
    Task { [log] in
      do {
        try await block()
      } catch is CancellationError {
        return
      } catch {
        log.warning("A contact was not asked for a session (\(errorTypeName(error)))")
      }
    }
  }
}
