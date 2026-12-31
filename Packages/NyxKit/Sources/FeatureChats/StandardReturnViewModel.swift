import NyxDomain
import NyxL10n
import Observation

extension PrivacyLevelResult {
  /// What a change of the level made outside Settings did not do, in the words Settings uses, or
  /// nil when it did all of it.
  public var failureKey: L10nKey? {
    switch self {
    case .applied: nil
    case .notSaved: .torForAllNotSaved
    case .notChanged, .failed: .torForAllNotChanged
    case .belowMain: .torOfferMainDevice
    }
  }
}

/// The way back to the level left through the offer of Standard: nyx-android's
/// `StandardReturnViewModel`. Nothing here switches without a tap.
@MainActor
@Observable
public final class StandardReturnViewModel {
  public private(set) var isShown = false

  @ObservationIgnored private let observeShown: @Sendable () -> AsyncStream<Bool>
  @ObservationIgnored private let drawn: @MainActor () -> Void
  @ObservationIgnored private let goBack: @Sendable () async -> PrivacyLevelResult?
  @ObservationIgnored private let report: @MainActor (L10nKey) -> Void
  @ObservationIgnored private var going = false

  public init(
    observeShown: @escaping @Sendable () -> AsyncStream<Bool>,
    drawn: @escaping @MainActor () -> Void,
    goBack: @escaping @Sendable () async -> PrivacyLevelResult?,
    report: @escaping @MainActor (L10nKey) -> Void
  ) {
    self.observeShown = observeShown
    self.drawn = drawn
    self.goBack = goBack
    self.report = report
  }

  /// Follows whether the row shows, for as long as the caller runs.
  public func observe() async {
    for await shown in observeShown() { isShown = shown }
  }

  /// The list drew the row.
  public func onRowDrawn() { drawn() }

  /// The change runs on a task of its own, so leaving the screen does not cut it short.
  public func onGoBack() {
    guard !going else { return }
    going = true
    let goBack = goBack
    Task {
      if let key = await goBack()?.failureKey { report(key) }
      going = false
    }
  }
}
