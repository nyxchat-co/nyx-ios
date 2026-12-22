import NyxDomain
import Observation

/// What a finished storage action tells the user.
public enum StorageNotice: Sendable, Hashable {
  case mediaRemoved(bytes: Int64)
  case nothingToRemove
  case chatCleared
  case failed
}

/// Everything the Storage screen renders.
public struct StorageUiState: Sendable, Hashable {
  public var isLoading: Bool
  public var usage: StorageUsage?
  public var autoDelete: AutoDeletePeriod
  /// The age the user picked and has not confirmed yet.
  public var pendingMediaAge: MediaAge?
  /// A shorter auto-delete period the user picked and has not confirmed yet.
  public var pendingAutoDelete: AutoDeletePeriod?
  public var isWorking: Bool
  public var notice: StorageNotice?

  public init(
    isLoading: Bool = true,
    usage: StorageUsage? = nil,
    autoDelete: AutoDeletePeriod = .off,
    pendingMediaAge: MediaAge? = nil,
    pendingAutoDelete: AutoDeletePeriod? = nil,
    isWorking: Bool = false,
    notice: StorageNotice? = nil
  ) {
    self.isLoading = isLoading
    self.usage = usage
    self.autoDelete = autoDelete
    self.pendingMediaAge = pendingMediaAge
    self.pendingAutoDelete = pendingAutoDelete
    self.isWorking = isWorking
    self.notice = notice
  }
}

/// Settings, Storage: the usage and the two phone-wide actions.
///
/// Android reads the usage in `init`. Here the screen reads it each time it comes on screen
/// (`refresh()`), which also is Android's `LifecycleResumeEffect`, and building the view model does
/// nothing: SwiftUI runs a screen's initializer on every evaluation of its parent and keeps only
/// the first `@State` value, so each discarded view model would otherwise read the usage too.
///
/// A read that a newer one overtakes is dropped, so an older answer never lands over a newer one
/// (a delete's refresh over the one the screen asked for as it appeared).
@MainActor
@Observable
public final class StorageViewModel: BaseViewModel {
  public private(set) var state = StorageUiState()

  private let getUsage: GetStorageUsageUseCase
  private let deleteOldMedia: DeleteOldMediaUseCase
  private let getAutoDelete: GetAutoDeletePeriodUseCase
  private let setAutoDelete: SetAutoDeletePeriodUseCase
  private let runAutoDelete: RunAutoDeleteUseCase

  @ObservationIgnored private var refreshJob: Task<Void, Never>?

  public init(
    getUsage: GetStorageUsageUseCase,
    deleteOldMedia: DeleteOldMediaUseCase,
    getAutoDelete: GetAutoDeletePeriodUseCase,
    setAutoDelete: SetAutoDeletePeriodUseCase,
    runAutoDelete: RunAutoDeleteUseCase,
    globalErrorHandler: (any ErrorHandler)? = nil
  ) {
    self.getUsage = getUsage
    self.deleteOldMedia = deleteOldMedia
    self.getAutoDelete = getAutoDelete
    self.setAutoDelete = setAutoDelete
    self.runAutoDelete = runAutoDelete
    super.init(logCategory: .settings, globalErrorHandler: globalErrorHandler)
  }

  /// Reads the usage and the auto-delete setting again; the screen calls it each time it is on
  /// screen, so it also picks up what a chat's detail changed.
  public func refresh() {
    refreshJob?.cancel()
    state.autoDelete = getAutoDelete()
    refreshJob = launchWithErrorHandling { [self] in
      do {
        let usage = try await getUsage()
        // Overtaken by a newer read, or the screen is gone
        try Task.checkCancellation()
        state.isLoading = false
        state.usage = usage
      } catch let cancellation as CancellationError {
        throw cancellation
      } catch {
        log.warning("Usage not read: \(errorTypeName(error))")
        state.isLoading = false
        state.notice = .failed
      }
    }
  }

  public func onDeleteMediaAgeChosen(_ age: MediaAge) {
    state.pendingMediaAge = age
  }

  public func onDeleteMediaDismissed() {
    state.pendingMediaAge = nil
  }

  /// Deletes the media older than the age the user picked. Ignored while an action runs, so a
  /// second tap deletes nothing twice.
  public func onDeleteMediaConfirmed() {
    guard let age = state.pendingMediaAge, !state.isWorking else { return }
    state.pendingMediaAge = nil
    state.isWorking = true
    state.notice = nil
    launchWithErrorHandling { [self] in
      let notice: StorageNotice
      do {
        let removal = try await deleteOldMedia(age)
        notice = removal.items == 0 ? .nothingToRemove : .mediaRemoved(bytes: removal.bytes)
      } catch let cancellation as CancellationError {
        throw cancellation
      } catch {
        log.warning("Media not removed: \(errorTypeName(error))")
        notice = .failed
      }
      state.isWorking = false
      state.notice = notice
      refresh()
    }
  }

  /// Saves `period` at once, unless it is shorter than the one in force: that deletes messages
  /// now, so it waits for `onAutoDeleteConfirmed()`.
  public func onAutoDeleteChosen(_ period: AutoDeletePeriod) {
    if period.isShorter(than: state.autoDelete) {
      state.pendingAutoDelete = period
      return
    }
    setAutoDelete(period)
    state.autoDelete = period
  }

  public func onAutoDeleteDismissed() {
    state.pendingAutoDelete = nil
  }

  /// Saves the shorter period the user picked and runs one auto-delete pass at once; the daily
  /// task keeps its schedule. While an action runs it only closes the sheet.
  public func onAutoDeleteConfirmed() {
    guard let period = state.pendingAutoDelete else { return }
    state.pendingAutoDelete = nil
    if state.isWorking { return }
    setAutoDelete(period)
    state.autoDelete = period
    state.isWorking = true
    state.notice = nil
    launchWithErrorHandling { [self] in
      var failed = false
      do {
        _ = try await runAutoDelete()
      } catch let cancellation as CancellationError {
        throw cancellation
      } catch {
        log.warning("Auto-delete pass failed: \(errorTypeName(error))")
        failed = true
      }
      state.isWorking = false
      if failed { state.notice = .failed }
      refresh()
    }
  }

  public func onNoticeShown() {
    state.notice = nil
  }
}
