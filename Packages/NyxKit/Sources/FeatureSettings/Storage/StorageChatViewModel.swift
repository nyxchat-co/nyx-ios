import NyxDomain
import Observation

/// The confirmation the user has been asked for and not answered yet: nyx-android's
/// `StorageChatConfirmation`.
public enum StorageChatConfirmation: Sendable, Hashable {
  case deleteMedia(MediaAge)
  case clearChat
}

/// Everything one chat's storage screen renders.
public struct StorageChatUiState: Sendable, Hashable {
  public var isLoading: Bool
  public var usage: ChatStorageUsage?
  public var confirmation: StorageChatConfirmation?
  public var isWorking: Bool
  public var notice: StorageNotice?
  /// Set once the chat is gone from the list of chats using storage; the screen leaves.
  public var isGone: Bool

  public init(
    isLoading: Bool = true,
    usage: ChatStorageUsage? = nil,
    confirmation: StorageChatConfirmation? = nil,
    isWorking: Bool = false,
    notice: StorageNotice? = nil,
    isGone: Bool = false
  ) {
    self.isLoading = isLoading
    self.usage = usage
    self.confirmation = confirmation
    self.isWorking = isWorking
    self.notice = notice
    self.isGone = isGone
  }
}

/// One chat's storage: its usage, "Delete media older than..." for it, and "Clear this chat on
/// this phone".
///
/// Android takes the conversation from its `SavedStateHandle`, and reads the usage in `init`; here
/// the screen names the conversation and reads the usage as it first appears (`onAppear()`).
@MainActor
@Observable
public final class StorageChatViewModel: BaseViewModel {
  public private(set) var state = StorageChatUiState()

  public let conversationId: String

  private let getChatUsage: GetChatStorageUsageUseCase
  private let deleteOldMedia: DeleteOldMediaUseCase
  private let clearChat: ClearChatOnThisPhoneUseCase

  @ObservationIgnored private var hasAppeared = false
  @ObservationIgnored private var refreshJob: Task<Void, Never>?

  public init(
    conversationId: String,
    getChatUsage: GetChatStorageUsageUseCase,
    deleteOldMedia: DeleteOldMediaUseCase,
    clearChat: ClearChatOnThisPhoneUseCase,
    globalErrorHandler: (any ErrorHandler)? = nil
  ) {
    self.conversationId = conversationId
    self.getChatUsage = getChatUsage
    self.deleteOldMedia = deleteOldMedia
    self.clearChat = clearChat
    super.init(logCategory: .settings, globalErrorHandler: globalErrorHandler)
  }

  /// The screen has appeared: reads the usage the first time, and does nothing on later calls.
  public func onAppear() {
    guard !hasAppeared else { return }
    hasAppeared = true
    refresh()
  }

  private func refresh() {
    refreshJob?.cancel()
    refreshJob = launchWithErrorHandling { [self] in
      do {
        let usage = try await getChatUsage(conversationId)
        try Task.checkCancellation()
        state.isLoading = false
        state.usage = usage
        state.isGone = usage == nil
      } catch let cancellation as CancellationError {
        throw cancellation
      } catch {
        log.warning("Chat usage not read: \(errorTypeName(error))")
        state.isLoading = false
        state.notice = .failed
      }
    }
  }

  public func onDeleteMediaAgeChosen(_ age: MediaAge) {
    state.confirmation = .deleteMedia(age)
  }

  public func onClearChatClicked() {
    state.confirmation = .clearChat
  }

  public func onConfirmationDismissed() {
    state.confirmation = nil
  }

  /// Does what the user confirmed. Ignored while an action runs, so a second tap does nothing
  /// twice.
  public func onConfirmed() {
    guard let confirmation = state.confirmation, !state.isWorking else { return }
    state.confirmation = nil
    state.isWorking = true
    state.notice = nil
    launchWithErrorHandling { [self] in
      let notice: StorageNotice
      do {
        switch confirmation {
        case .deleteMedia(let age):
          let removal = try await deleteOldMedia(age, conversationId: conversationId)
          notice = removal.items == 0 ? .nothingToRemove : .mediaRemoved(bytes: removal.bytes)
        case .clearChat:
          let cleared = try await clearChat(conversationId)
          notice = cleared.messages == 0 ? .nothingToRemove : .chatCleared
        }
      } catch let cancellation as CancellationError {
        throw cancellation
      } catch {
        log.warning("Storage action failed: \(errorTypeName(error))")
        notice = .failed
      }
      state.isWorking = false
      state.notice = notice
      refresh()
    }
  }

  public func onNoticeShown() {
    state.notice = nil
  }
}
