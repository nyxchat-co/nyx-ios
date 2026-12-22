import NyxDomain
import Observation

/// Where the report stands on the Diagnostics screen.
public enum DiagnosticsPhase: Sendable, Hashable {
  /// The log is shown; nothing is sealed.
  case review
  /// The report with this code is sealed and on its way.
  case sending(code: String)
  case sent(code: String)
  /// The report with this code is sealed and did not arrive; the next press sends it again.
  case kept(code: String)
  /// The log could not be sealed.
  case failed
}

public struct DiagnosticsUiState: Sendable, Hashable {
  public var lines: [String] = []
  public var phase = DiagnosticsPhase.review
  /// Whether the raw report is open; it is closed until the person asks for it.
  public var rawShown = false

  public init() {}
}

/// Settings, About, Send diagnostics: the lines of the log as a report would hold them, the button
/// that seals and sends them, and the one that empties the log. Nothing is sent until the button.
///
/// The send is a task of this view model: leaving the screen cancels it, and the sealed report
/// waits for the next press.
@MainActor
@Observable
public final class DiagnosticsViewModel {
  public private(set) var state = DiagnosticsUiState()

  @ObservationIgnored private let repository: any DiagnosticsRepository
  @ObservationIgnored private var sending: Task<Void, Never>?

  public init(repository: any DiagnosticsRepository) {
    self.repository = repository
  }

  /// Reads the log and what waits for a press; run each time the screen appears.
  public func onAppear() async {
    state.lines = await repository.lines()
    if sending == nil, let code = repository.pendingCode() {
      state.phase = .kept(code: code)
    }
  }

  public func onDisappear() {
    sending?.cancel()
  }

  public func onSendClicked() {
    guard sending == nil else { return }
    if case .sent = state.phase { return }
    sending = Task {
      defer { sending = nil }
      do {
        let code = try await repository.seal()
        state.phase = .sending(code: code)
        try await repository.send()
        state.phase = .sent(code: code)
        state.lines = []
      } catch is CancellationError {
        if let code = repository.pendingCode() { state.phase = .kept(code: code) }
      } catch {
        state.phase = repository.pendingCode().map { .kept(code: $0) } ?? .failed
      }
    }
  }

  public func onRawToggled() {
    state.rawShown.toggle()
  }

  public func onClearClicked() async {
    guard sending == nil else { return }
    await repository.clear()
    state = DiagnosticsUiState()
  }
}

extension DiagnosticsPhase {
  /// The code of the report the phase is about.
  var code: String? {
    switch self {
    case .sending(let code), .sent(let code), .kept(let code): code
    case .review, .failed: nil
    }
  }
}
