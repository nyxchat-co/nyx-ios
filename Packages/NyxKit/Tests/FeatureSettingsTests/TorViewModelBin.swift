import Foundation
import os

@testable import FeatureSettings

/// Keeps the view models a test makes and clears them when the test ends. A view model's jobs hold
/// it until it is cleared, so one that is never cleared keeps its streams and tasks alive for the
/// rest of the run.
final class TorViewModelBin: Sendable {
  private let kept = OSAllocatedUnfairLock(initialState: [TorSettingsViewModel]())

  func keep(_ viewModel: TorSettingsViewModel) -> TorSettingsViewModel {
    kept.withLock { $0.append(viewModel) }
    return viewModel
  }

  deinit {
    let viewModels = kept.withLock { $0 }
    Task { @MainActor in
      for viewModel in viewModels { viewModel.clear() }
    }
  }
}
