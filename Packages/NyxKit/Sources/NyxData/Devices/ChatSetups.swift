import Foundation
import NyxDomain
import NyxFoundation
import NyxPersistence
import os

/// Which chat of a linked device cannot be written in yet: at Maximum, one the device has no DID of
/// its own in, or one the main device's list does not name yet; below it, one whose DID is a mailbox
/// the list does not name, which the other side cannot know. nyx-android's `RoomChatSetups`.
public struct ChatSetups: ChatSetupDirectory {
  private let store: DeviceStore
  private let anonymity: any MaximumAnonymityRepository
  private let isMailbox: @Sendable (_ did: String) async -> Bool
  private let mayCall: @Sendable (_ did: String) async -> Bool
  private let log = NyxLog(.chat)

  public init(
    store: DeviceStore, anonymity: any MaximumAnonymityRepository,
    isMailbox: @escaping @Sendable (String) async -> Bool,
    mayCall: @escaping @Sendable (String) async -> Bool = { _ in true }
  ) {
    self.store = store
    self.anonymity = anonymity
    self.isMailbox = isMailbox
    self.mayCall = mayCall
  }

  public func observe(_ conversationId: String) -> AsyncStream<ChatSetup?> {
    atLevel(store.observeChatWithoutDevice(conversation: conversationId)) { chat, atMaximum in
      guard let chat, await shows(chat, atMaximum: atMaximum) else { return nil }
      return chat.queued ? ChatSetup.beingSetUp : .notSetUp
    }
  }

  public func observeNotReady() -> AsyncStream<Set<String>> {
    atLevel(store.observeChatsWithoutDevice()) { chats, atMaximum in
      var shown: Set<String> = []
      for (id, chat) in chats {
        if await shows(chat, atMaximum: atMaximum) { shown.insert(id) }
      }
      return shown
    }
  }

  /// With `mayCall`, which is `LinkedCallRule.allows`, asked of the DID of this device.
  public func observeNoCall() -> AsyncStream<Set<String>> {
    atLevel(store.observeCallChats()) { chats, atMaximum in
      var none: Set<String> = []
      for (id, chat) in chats.missing {
        if await shows(chat, atMaximum: atMaximum) { none.insert(id) }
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
      return await shows(chat, atMaximum: anonymity.isOn)
    } catch {
      log.warning("Whether a chat is set up was not read: \(errorTypeName(error))")
      return false
    }
  }

  private func shows(_ chat: ChatWithoutDevice, atMaximum: Bool) async -> Bool {
    if atMaximum { return true }
    guard let own = chat.unnamed else { return false }
    return await isMailbox(own)
  }

  /// `answer` of what `values` read at the level that is on: the first once both are known, then each
  /// change. A read that fails ends the stream.
  private func atLevel<Value: Sendable, Answer: Sendable & Equatable>(
    _ values: AsyncThrowingStream<Value, any Error>,
    _ answer: @escaping @Sendable (Value, _ atMaximum: Bool) async -> Answer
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
    let task = Task { [anonymity, log] in
      async let answers: Void = {
        var sent: Answer?
        for await (value, atMaximum) in inputs {
          let next = await answer(value, atMaximum)
          if sent == next { continue }
          sent = next
          continuation.yield(next)
        }
      }()
      await withTaskGroup(of: Void.self) { group in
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
