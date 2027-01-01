import Foundation
import NyxDomain
import NyxFoundation
import NyxPersistence
import os

/// Which chat of a linked device cannot be written in yet: at Maximum, one the device has no DID of
/// its own in, or one the main device's list does not name yet; below it, one whose DID is a mailbox
/// the list does not name, which the other side cannot know. nyx-android's `RoomChatSetups`.
///
/// The person may ask for one chat at Maximum (`ask`). The ask runs in a task of its own, so leaving
/// the screen takes nothing back, and the chat says from then on that it is being set up. Done, it is
/// noted under the DID, so it ends with it, and `answerWithin` later the chat says that the main
/// device has to be opened.
///
/// Right after an unlock whether a DID is a mailbox may not be told yet, Navia still opening. Nothing
/// is said then of a chat that hangs on it, so no line, no word and no mark that one was seen, and it
/// is read again once the session is open.
public struct ChatSetups: ChatSetupDirectory {
  /// What an ask is made with.
  public struct Asking: Sendable {
    let minter: DeviceMinter
    let waits: FirstWriteWait

    public init(minter: DeviceMinter, waits: FirstWriteWait) {
      self.minter = minter
      self.waits = waits
    }
  }

  /// How long an open main device takes to answer an ask, in ms.
  static let answerWithin: Int64 = 2 * 60 * 1_000

  /// The chats being asked for now, and who watches them.
  private struct Asked: Sendable {
    var tasks: [String: Task<Bool, Never>?] = [:]
    var watchers: [UUID: AsyncStream<Set<String>>.Continuation] = [:]
  }

  /// A chat as `observe` reads it: nil where it can be written in.
  private struct Row: Sendable, Equatable {
    let chat: ChatWithoutDevice?
    let atMaximum: Bool
  }

  private let store: DeviceStore
  private let anonymity: any MaximumAnonymityRepository
  private let isMailbox: @Sendable (_ did: String) async -> Bool?
  private let session: any SessionOpenWaiting
  private let asking: (@Sendable () -> Asking)?
  private let clock: any NyxClock
  private let sleeper: any Clock<Duration>
  private let asked = OSAllocatedUnfairLock(initialState: Asked())
  private let mayCall: @Sendable (_ did: String) async -> Bool
  private let log = NyxLog(.chat)

  /// `isMailbox` is nil while that cannot be told.
  public init(
    store: DeviceStore, anonymity: any MaximumAnonymityRepository,
    isMailbox: @escaping @Sendable (String) async -> Bool?, session: any SessionOpenWaiting,
    asking: (@Sendable () -> Asking)? = nil,
    clock: any NyxClock = SystemClock(), sleeper: any Clock<Duration> = ContinuousClock(),
    mayCall: @escaping @Sendable (String) async -> Bool = { _ in true }
  ) {
    self.store = store
    self.anonymity = anonymity
    self.isMailbox = isMailbox
    self.session = session
    self.asking = asking
    self.clock = clock
    self.sleeper = sleeper
    self.mayCall = mayCall
  }

  public func observe(_ conversationId: String) -> AsyncStream<ChatSetup?> {
    let rows = atLevel(store.observeChatWithoutDevice(conversation: conversationId)) {
      chat, atMaximum -> Row? in
      guard let chat else { return Row(chat: nil, atMaximum: atMaximum) }
      guard let isShown = await shows(chat, atMaximum: atMaximum) else { return nil }
      return Row(chat: isShown ? chat : nil, atMaximum: atMaximum)
    }
    return told(rows, asking: observeAsking(conversationId))
  }

  public func observeNotReady() -> AsyncStream<Set<String>> {
    atLevel(store.observeChatsWithoutDevice()) { chats, atMaximum in
      var shown: Set<String> = []
      for (id, chat) in chats {
        if await shows(chat, atMaximum: atMaximum) != false { shown.insert(id) }
      }
      return shown
    }
  }

  /// With `mayCall`, which is `LinkedCallRule.allows`, asked of the DID of this device.
  public func observeNoCall() -> AsyncStream<Set<String>> {
    atLevel(store.observeCallChats()) { chats, atMaximum in
      var none: Set<String> = []
      for (id, chat) in chats.missing {
        if await shows(chat, atMaximum: atMaximum) != false { none.insert(id) }
      }
      for (id, did) in chats.ownDids {
        if !(await mayCall(did)) { none.insert(id) }
      }
      return none
    }
  }

  public func isNotReady(_ conversationId: String) async -> Bool {
    do {
      guard let chat = try await store.chatWithoutDevice(conversation: conversationId)
      else { return false }
      if let isShown = await shows(chat, atMaximum: anonymity.isOn) { return isShown }
      try await session.waitUntilSessionOpen()
      return await shows(chat, atMaximum: anonymity.isOn) ?? true
    } catch is CancellationError {
      return true
    } catch {
      log.warning("Whether a chat is set up was not read: \(errorTypeName(error))")
      return false
    }
  }

  public func offersAsk() async -> Bool {
    guard asking != nil, anonymity.isOn else { return false }
    do {
      guard try await pairIsMailbox() == true else { return false }
      return try await store.mainHoldsUnmoved()
    } catch {
      log.warning("Whether a chat can be asked for was not read: \(errorTypeName(error))")
      return false
    }
  }

  public func ask(_ conversationId: String) async -> Bool {
    guard await offersAsk(), let asking else { return false }
    // One ask for a chat at a time: a second press is the first one's
    let isFirst = change { asked in
      if asked.tasks.keys.contains(conversationId) { return false }
      asked.tasks.updateValue(nil, forKey: conversationId)
      return true
    }
    guard isFirst else { return true }
    let run = Task { [self] () -> Bool in
      defer { change { $0.tasks[conversationId] = nil } }
      do {
        let with = asking()
        return try await with.minter.ask(conversationId) { did in
          try await store.noteSetupAsked(did, at: clock.currentTimeMillis)
          // What the person asked for waits for no first hours
          try await with.waits.hasten(did)
        }
      } catch {
        log.warning("A chat was not asked for: \(errorTypeName(error))")
        return false
      }
    }
    asked.withLock { asked in
      if asked.tasks.keys.contains(conversationId) {
        asked.tasks.updateValue(run, forKey: conversationId)
      }
    }
    return await run.value
  }

  public func isShown(_ conversationId: String, offer: Bool) async -> Bool {
    do {
      return try await store.isSetupShown(conversationId, offer: offer)
    } catch {
      log.warning("Whether an ask was explained was not read: \(errorTypeName(error))")
      return true
    }
  }

  public func shown(_ conversationId: String, offer: Bool) async {
    do {
      try await store.noteSetupShown(conversationId, offer: offer)
    } catch {
      log.warning("That an ask was explained was not kept: \(errorTypeName(error))")
    }
  }

  /// The erase of the phone: the asks of the account that is going end.
  public func forget() {
    let tasks = change { asked in
      let running = asked.tasks.values.compactMap { $0 }
      asked.tasks = [:]
      return running
    }
    for task in tasks { task.cancel() }
  }

  /// nil while it hangs on whether a DID is a mailbox, and that cannot be told.
  private func shows(_ chat: ChatWithoutDevice, atMaximum: Bool) async -> Bool? {
    if atMaximum { return true }
    guard let own = chat.unnamed else { return false }
    return await isMailbox(own)
  }

  /// Whether the pair with the main device is a mailbox, nil while that cannot be told; false on
  /// the main device.
  private func pairIsMailbox() async throws -> Bool? {
    guard let main = try await store.ownDevices().first(where: \.main) else { return false }
    return await isMailbox(main.linkOurDid)
  }

  /// An old chat this device has no DID in is one nothing is being done for, and so is every chat
  /// at Maximum where the link pair is no mailbox: nothing is made there. At Maximum what can be
  /// offered hangs on the pair too, so nothing is said until it can be told: nil where it cannot.
  private func state(of chat: ChatWithoutDevice, atMaximum: Bool) async -> ChatSetup? {
    guard atMaximum else { return chat.queued ? .beingSetUp : .notSetUp }
    do {
      var pair = try await pairIsMailbox()
      if pair == nil {
        try await session.waitUntilSessionOpen()
        pair = try await pairIsMailbox()
      }
      return pair.map { $0 && chat.queued ? .beingSetUp : .notSetUp }
    } catch {
      return .notSetUp
    }
  }

  /// What each row says, and for a chat asked for a moment ago what it says once the wait for an
  /// answer is over. A newer row ends the wait of the one before.
  private func told(_ rows: AsyncStream<Row>, asking: AsyncStream<Bool>) -> AsyncStream<ChatSetup?>
  {
    let (stream, continuation) = AsyncStream.makeStream(
      of: ChatSetup?.self, bufferingPolicy: .bufferingNewest(1))
    let (inputs, input) = AsyncStream.makeStream(
      of: (row: Row, isAsking: Bool).self, bufferingPolicy: .bufferingNewest(1))
    let latest = OSAllocatedUnfairLock(initialState: (row: Row?.none, isAsking: false))
    let sent = OSAllocatedUnfairLock(initialState: ChatSetup??.none)
    let emit: @Sendable (ChatSetup?) -> Void = { setup in
      let isNew = sent.withLock { sent in
        if sent == .some(setup) { return false }
        sent = .some(setup)
        return true
      }
      if isNew { continuation.yield(setup) }
    }
    let feed: @Sendable (@Sendable (inout (row: Row?, isAsking: Bool)) -> Void) -> Void = {
      change in
      latest.withLock { latest in
        change(&latest)
        if let row = latest.row { input.yield((row, latest.isAsking)) }
      }
    }
    let task = Task {
      async let answers: Void = {
        var telling: Task<Void, Never>?
        for await (row, isAsking) in inputs {
          telling?.cancel()
          await telling?.value
          telling = Task { await tell(row, isAsking: isAsking, emit) }
        }
        telling?.cancel()
        await telling?.value
      }()
      let watching = Task {
        for await isAsking in asking { feed { $0.isAsking = isAsking } }
      }
      for await row in rows { feed { $0.row = row } }
      watching.cancel()
      input.finish()
      await answers
      continuation.finish()
    }
    continuation.onTermination = { _ in task.cancel() }
    return stream
  }

  private func tell(_ row: Row, isAsking: Bool, _ emit: @Sendable (ChatSetup?) -> Void) async {
    guard let chat = row.chat else { return emit(nil) }
    if isAsking { return emit(.settingUp) }
    guard row.atMaximum, let askedAt = chat.askedAt else {
      let setup = await state(of: chat, atMaximum: row.atMaximum)
      if let setup, !Task.isCancelled { emit(setup) }
      return
    }
    let left = askedAt + Self.answerWithin - clock.currentTimeMillis
    // A clock set back leaves more than the whole wait
    if (1...Self.answerWithin).contains(left) {
      emit(.settingUp)
      try? await sleeper.sleep(for: .milliseconds(left))
    }
    if !Task.isCancelled { emit(.waitingForMain) }
  }

  /// Changes the chats being asked for and tells who watches them.
  @discardableResult
  private func change<Value: Sendable>(_ body: @Sendable (inout Asked) -> Value) -> Value {
    asked.withLock { asked in
      let value = body(&asked)
      let ids = Set(asked.tasks.keys)
      for watcher in asked.watchers.values { watcher.yield(ids) }
      return value
    }
  }

  /// Whether `conversationId` is being asked for, now and at each change.
  private func observeAsking(_ conversationId: String) -> AsyncStream<Bool> {
    let (ids, continuation) = AsyncStream.makeStream(
      of: Set<String>.self, bufferingPolicy: .bufferingNewest(1))
    let watcher = UUID()
    asked.withLock { asked in
      asked.watchers[watcher] = continuation
      continuation.yield(Set(asked.tasks.keys))
    }
    continuation.onTermination = { [asked] _ in
      _ = asked.withLock { $0.watchers.removeValue(forKey: watcher) }
    }
    return AsyncStream { output in
      let task = Task {
        for await ids in ids { output.yield(ids.contains(conversationId)) }
        output.finish()
      }
      output.onTermination = { _ in task.cancel() }
    }
  }

  /// `answer` of what `values` read at the level that is on: the first once both are known, then each
  /// change, and again once the session is open. Where `answer` is nil nothing is yielded. A read
  /// that fails ends the stream.
  private func atLevel<Value: Sendable, Answer: Sendable & Equatable>(
    _ values: AsyncThrowingStream<Value, any Error>,
    _ answer: @escaping @Sendable (Value, _ atMaximum: Bool) async -> Answer?
  ) -> AsyncStream<Answer> {
    let (stream, continuation) = AsyncStream.makeStream(
      of: Answer.self, bufferingPolicy: .bufferingNewest(1))
    let (inputs, input) = AsyncStream.makeStream(
      of: (value: Value, atMaximum: Bool).self, bufferingPolicy: .bufferingNewest(1))
    let latest = OSAllocatedUnfairLock(initialState: (value: Value?.none, atMaximum: Bool?.none))
    let feed: @Sendable (@Sendable (inout (value: Value?, atMaximum: Bool?)) -> Void) -> Void = {
      change in
      latest.withLock { latest in
        change(&latest)
        guard let value = latest.value, let atMaximum = latest.atMaximum else { return }
        input.yield((value, atMaximum))
      }
    }
    let task = Task { [anonymity, session, log] in
      async let answers: Void = {
        var sent: Answer?
        for await (value, atMaximum) in inputs {
          guard let next = await answer(value, atMaximum), sent != next else { continue }
          sent = next
          continuation.yield(next)
        }
      }()
      await withTaskGroup(of: Void.self) { group in
        group.addTask {
          do { try await session.waitUntilSessionOpen() } catch { return }
          feed { _ in }
        }
        group.addTask {
          for await atMaximum in anonymity.observe() { feed { $0.atMaximum = atMaximum } }
        }
        group.addTask {
          do {
            for try await value in values { feed { $0.value = value } }
          } catch {
            log.warning("Whether a chat is set up was not read: \(errorTypeName(error))")
            continuation.finish()
          }
        }
      }
      input.finish()
      await answers
      continuation.finish()
    }
    continuation.onTermination = { _ in task.cancel() }
    return stream
  }
}
