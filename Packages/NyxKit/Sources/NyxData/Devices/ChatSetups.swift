import Foundation
import NyxDomain
import NyxFoundation
import NyxPersistence
import os

/// Which chat of a linked device cannot be written in yet: at Maximum, one the device has no DID of
/// its own in. nyx-android's `RoomChatSetups`.
public struct ChatSetups: ChatSetupDirectory {
  private let store: DeviceStore
  private let anonymity: any MaximumAnonymityRepository
  private let log = NyxLog(.chat)

  public init(store: DeviceStore, anonymity: any MaximumAnonymityRepository) {
    self.store = store
    self.anonymity = anonymity
  }

  private struct Latest {
    var atMaximum: Bool?
    var chat: ChatWithoutDevice??
    var sent: ChatSetup??
  }

  public func observe(_ conversationId: String) -> AsyncStream<ChatSetup?> {
    let (stream, continuation) = AsyncStream.makeStream(
      of: ChatSetup?.self, bufferingPolicy: .bufferingNewest(1))
    let latest = OSAllocatedUnfairLock(initialState: Latest())
    let publish: @Sendable (@Sendable (inout Latest) -> Void) -> Void = { change in
      latest.withLock { latest in
        change(&latest)
        guard let atMaximum = latest.atMaximum, let chat = latest.chat else { return }
        let setup: ChatSetup? =
          atMaximum ? chat.map { $0.queued ? .beingSetUp : .notSetUp } : nil
        if latest.sent == .some(setup) { return }
        latest.sent = .some(setup)
        continuation.yield(setup)
      }
    }
    let task = Task { [store, anonymity, log] in
      await withTaskGroup(of: Void.self) { group in
        group.addTask {
          for await atMaximum in anonymity.observe() { publish { $0.atMaximum = atMaximum } }
        }
        group.addTask {
          do {
            for try await chat in store.observeChatWithoutDevice(conversation: conversationId) {
              publish { $0.chat = .some(chat) }
            }
          } catch {
            log.warning("Whether a chat is set up was not read: \(errorTypeName(error))")
          }
        }
      }
      continuation.finish()
    }
    continuation.onTermination = { _ in task.cancel() }
    return stream
  }
}
