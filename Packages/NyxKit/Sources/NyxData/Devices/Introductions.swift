import Foundation
import NyxDomain
import NyxFoundation
import NyxNetwork
import NyxProtocol
import os

/// Whether a contact can know this linked device yet (navia's `docs/protocol.md`, 7.6 and 7.7).
/// Below Maximum the main device sends a contact the list that names it only behind a frame of its
/// own, behind a live message of that contact, or when this device asks for the chat (`announce`).
/// An `init` or a call sent before that is dropped and has woken the contact for nothing, so none
/// goes until the pair has been heard from or the chat was announced. On the main device, at
/// Maximum and between our own devices nothing waits.
///
/// What was announced and what waits for it is held in memory only; the lock and the erase clear
/// it. nyx-android's `Introductions`.
public final class Introductions: AppLockCleanup {
  /// How long a call waits for the main device to announce its chat.
  public static let callWait: Duration = .seconds(3)
  /// An ask is waited for this many times over: as long as the main device may still serve it.
  private static let waits = 10

  private struct State: Sendable {
    /// Moved by `forget`: an ask of an earlier one records and runs nothing.
    var generation = 0
    var announced: Set<CodeUnitKey> = []
    /// The asks under way, by chat: what each will answer.
    var asking: [CodeUnitKey: AsyncOneShot<Bool>] = [:]
    /// By chat, the pairs that ask for a session once it is announced.
    var waiting: [CodeUnitKey: Set<RatchetPair>] = [:]
  }

  private let directory: DeviceDirectory
  private let requests: @Sendable () -> any MainDeviceAsking
  private let atMaximum: @Sendable () async throws -> Bool
  private let heard: @Sendable (_ ourDid: String, _ peerDid: String) async throws -> Bool
  private let chatOf: @Sendable (_ ourDid: String, _ peerRoot: String) async throws -> String?
  private let askSession: @Sendable (_ ourDid: String, _ peerDid: String) async -> Void
  private let clock: any Clock<Duration>
  private let state = OSAllocatedUnfairLock(initialState: State())
  private let log = NyxLog(.chat)

  public init(
    directory: DeviceDirectory,
    requests: @escaping @Sendable () -> any MainDeviceAsking,
    atMaximum: @escaping @Sendable () async throws -> Bool,
    heard: @escaping @Sendable (String, String) async throws -> Bool,
    chatOf: @escaping @Sendable (String, String) async throws -> String?,
    askSession: @escaping @Sendable (String, String) async -> Void,
    clock: any Clock<Duration> = ContinuousClock()
  ) {
    self.directory = directory
    self.requests = requests
    self.atMaximum = atMaximum
    self.heard = heard
    self.chatOf = chatOf
    self.askSession = askSession
    self.clock = clock
  }

  /// Whether `peerDid` can know our `ourDid`: a frame to it, and a call, would be taken.
  public func isKnown(ourDid: String, peerDid: String) async throws -> Bool {
    if try await nothingWaits() { return true }
    let peerRoot = try await directory.rootOf(peerDid)
    if KotlinText.equals(peerRoot, try await directory.rootOf(ourDid)) { return true }
    if try await heard(ourDid, peerDid) { return true }
    // A pair of no chat has nothing to ask for
    guard let conversationId = try await chatOf(ourDid, peerRoot) else { return true }
    return state.withLock { $0.announced.contains(CodeUnitKey(conversationId)) }
  }

  /// Asks the main device to announce the chat `conversationId` and waits up to `wait`. True once
  /// its contacts can know this device; an answer that comes later counts all the same, and runs
  /// what waits for it.
  @discardableResult
  public func ensure(_ conversationId: String, wait: Duration) async -> Bool {
    guard let open = try? await nothingWaits() else { return false }
    if open { return true }
    guard let answer = ask(conversationId) else { return true }
    return (try? await withTimeoutOrNil(wait, clock: clock) { try await answer.value() }) ?? false
  }

  /// Whether `ourDid` may ask `peerDid` for a session now. Where it may not, the main device is
  /// asked for their chat, and the pair asks once the chat is announced.
  public func mayOpen(ourDid: String, peerDid: String) async -> Bool {
    do {
      if try await isKnown(ourDid: ourDid, peerDid: peerDid) { return true }
      let peerRoot = try await directory.rootOf(peerDid)
      guard let conversationId = try await chatOf(ourDid, peerRoot) else { return true }
      let open = state.withLock { state in
        let chat = CodeUnitKey(conversationId)
        if state.announced.contains(chat) { return true }
        state.waiting[chat, default: []].insert(RatchetPair(ourDid: ourDid, peerDid: peerDid))
        return false
      }
      if !open { _ = ask(conversationId) }
      return open
    } catch {
      // The type only: the message of a failure can carry identifiers.
      log.warning("Whether a contact knows this device was not read (\(errorTypeName(error)))")
      return false
    }
  }

  /// The lock and the erase: nothing is remembered, and no wait goes on.
  public func forget() {
    let pending = state.withLock { state in
      let pending = Array(state.asking.values)
      state = State(generation: state.generation + 1)
      return pending
    }
    for answer in pending { answer.complete(false) }
  }

  @MainActor public func onLocked() { forget() }

  private func nothingWaits() async throws -> Bool {
    if try await atMaximum() { return true }
    return try await directory.isMain()
  }

  /// Nil when the chat is announced already; else what the ask for it will answer, sent now
  /// unless one is under way.
  private func ask(_ conversationId: String) -> AsyncOneShot<Bool>? {
    let chat = CodeUnitKey(conversationId)
    let (answer, started) = state.withLock { state -> (AsyncOneShot<Bool>?, Int?) in
      if state.announced.contains(chat) { return (nil, nil) }
      if let under = state.asking[chat] { return (under, nil) }
      let answer = AsyncOneShot<Bool>()
      state.asking[chat] = answer
      return (answer, state.generation)
    }
    if let answer, let started {
      Task { [self] in await run(conversationId, answer: answer, generation: started) }
    }
    return answer
  }

  private func run(_ conversationId: String, answer: AsyncOneShot<Bool>, generation: Int) async {
    var known = false
    for _ in 0..<Self.waits {
      guard state.withLock({ $0.generation == generation }) else { return }
      let reply = await requests().askOnce(
        Ask.announce, args: JSONObject(["conv": .string(conversationId)]),
        timeout: RootRequests.timeout)
      switch reply {
      case .timedOut: continue
      case .done: known = true
      // A main device that does not know the word has announced at linking, by its own rule
      case .failed(let error): known = KotlinText.equals(error, RootRequests.errorUnsupported)
      case .noMainDevice: break
      }
      break
    }
    let chat = CodeUnitKey(conversationId)
    let pairs = state.withLock { state -> Set<RatchetPair> in
      guard state.generation == generation else { return [] }
      state.asking[chat] = nil
      if !known { return [] }
      state.announced.insert(chat)
      return state.waiting.removeValue(forKey: chat) ?? []
    }
    answer.complete(known)
    for pair in pairs { await askSession(pair.ourDid, pair.peerDid) }
  }
}
