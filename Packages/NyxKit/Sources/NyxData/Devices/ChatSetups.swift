import Foundation
import NyxDomain
import NyxFoundation
import NyxPersistence
import os

/// Which chat of a linked device cannot be written in yet: at Maximum, one the device has no DID of
/// its own in, or one the main device's list does not name yet. nyx-android's `RoomChatSetups`.
public struct ChatSetups: ChatSetupDirectory {
  private let store: DeviceStore
  private let anonymity: any MaximumAnonymityRepository
  private let log = NyxLog(.chat)

  public init(store: DeviceStore, anonymity: any MaximumAnonymityRepository) {
    self.store = store
    self.anonymity = anonymity
  }

  public func observe(_ conversationId: String) -> AsyncStream<ChatSetup?> {
    atMaximum(store.observeChatWithoutDevice(conversation: conversationId), else: nil) {
      chat in chat.map { $0.queued ? .beingSetUp : .notSetUp }
    }
  }

  public func observeNotReady() -> AsyncStream<Set<String>> {
    atMaximum(store.observeChatsWithoutDevice(), else: []) { $0 }
  }

  public func isNotReady(_ conversationId: String) async -> Bool {
    guard anonymity.isOn else { return false }
    do {
      return try await store.isChatWithoutDevice(conversation: conversationId)
    } catch {
      log.warning("Whether a chat is set up was not read: \(errorTypeName(error))")
      return false
    }
  }

  private struct Latest<Value: Sendable, Answer: Sendable> {
    var atMaximum: Bool?
    var value: Value?
    var sent: Answer?
  }

  /// `answer` of what `values` read while the level is Maximum, `below` under it: the first once
  /// both are known, then each change. A read that fails ends the stream.
  private func atMaximum<Value: Sendable, Answer: Sendable & Equatable>(
    _ values: AsyncThrowingStream<Value, any Error>, else below: Answer,
    _ answer: @escaping @Sendable (Value) -> Answer
  ) -> AsyncStream<Answer> {
    let (stream, continuation) = AsyncStream.makeStream(
      of: Answer.self, bufferingPolicy: .bufferingNewest(1))
    let latest = OSAllocatedUnfairLock(initialState: Latest<Value, Answer>())
    let publish: @Sendable (@Sendable (inout Latest<Value, Answer>) -> Void) -> Void = { change in
      latest.withLock { latest in
        change(&latest)
        guard let atMaximum = latest.atMaximum, let value = latest.value else { return }
        let next = atMaximum ? answer(value) : below
        if latest.sent == next { return }
        latest.sent = next
        continuation.yield(next)
      }
    }
    let task = Task { [anonymity, log] in
      await withTaskGroup(of: Void.self) { group in
        group.addTask {
          for await atMaximum in anonymity.observe() { publish { $0.atMaximum = atMaximum } }
        }
        group.addTask {
          do {
            for try await value in values { publish { $0.value = value } }
          } catch {
            log.warning("Whether a chat is set up was not read: \(errorTypeName(error))")
            continuation.finish()
          }
        }
      }
      continuation.finish()
    }
    continuation.onTermination = { _ in task.cancel() }
    return stream
  }
}
