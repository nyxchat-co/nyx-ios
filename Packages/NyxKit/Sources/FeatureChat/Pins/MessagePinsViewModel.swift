import Foundation
import NyxDomain
import NyxFoundation
import NyxL10n
import Observation

/// The pins of one chat screen: the ones that hold on its messages, which of them the banner shows,
/// and the choice that pins a message or takes its pin off.
///
/// The write is the repository's and runs to its end even when the screen goes; a refusal is told
/// through `notices`. Nothing starts in `init`: the screen calls `onAppear()`, which starts the
/// observation once. A pin that runs out leaves the list at its time, with no frame from anyone.
@MainActor
@Observable
public final class MessagePinsViewModel: BaseViewModel {
  /// The pins that hold, the newest first.
  public private(set) var pins: [MessagePin] = []

  /// The place in `pins` of the pin the banner shows.
  public private(set) var shown = 0

  public let conversationId: String

  @ObservationIgnored private let observePinsUseCase: ObservePinsUseCase
  @ObservationIgnored private let setPinUseCase: any UseCase<SetMessagePinParams, PinOutcome>
  @ObservationIgnored private let now: @Sendable () -> Int64
  @ObservationIgnored private let noticeSource = ViewModelEvents<L10nKey>()
  @ObservationIgnored private var hasAppeared = false
  @ObservationIgnored private var held: [MessagePin] = []
  @ObservationIgnored private var expiry: Task<Void, Never>?

  public init(
    conversationId: String,
    observePinsUseCase: ObservePinsUseCase,
    setPinUseCase: any UseCase<SetMessagePinParams, PinOutcome>,
    now: @escaping @Sendable () -> Int64 = { Int64(Date().timeIntervalSince1970 * 1_000) },
    globalErrorHandler: (any ErrorHandler)? = nil
  ) {
    self.conversationId = conversationId
    self.observePinsUseCase = observePinsUseCase
    self.setPinUseCase = setPinUseCase
    self.now = now
    super.init(logCategory: .chat, globalErrorHandler: globalErrorHandler)
  }

  /// One-shot refusals, as keys.
  public var notices: AsyncStream<L10nKey> { noticeSource.stream }

  /// The local ids of the pinned messages.
  var pinnedIds: Set<String> { Set(pins.map(\.messageId)) }

  /// The pin the banner shows.
  var banner: MessagePin? { pins.indices.contains(shown) ? pins[shown] : nil }

  public func onAppear() {
    guard !hasAppeared, !conversationId.isEmpty else { return }
    hasAppeared = true
    launchWithErrorHandling { [self] in
      for try await next in observePinsUseCase(conversationId: conversationId) {
        held = next
        refresh()
      }
    }
  }

  /// A tap on the banner: the message it shows, which the list jumps to, and the banner moves on
  /// to the next older pin, round again after the oldest.
  func bannerTapped() -> String? {
    guard let target = banner?.messageId else { return nil }
    shown = (shown + 1) % pins.count
    return target
  }

  /// Pins `messageId` for `duration`, or takes the pin off when `duration` is nil.
  func set(_ messageId: String, for duration: PinDuration?) {
    let until = duration?.until(from: now())
    launchWithErrorHandling { [self] in
      do {
        let outcome = try await setPinUseCase(
          SetMessagePinParams(messageId: messageId, until: until))
        if outcome == .refused { noticeSource.send(.pinRefused) }
      } catch is CancellationError {
        throw CancellationError()
      } catch {
        log.error("Pin failed: \(errorTypeName(error))")
        noticeSource.send(.pinRefused)
      }
    }
  }

  /// Takes `held` through the clock: the pins that hold, newest first, and a wake-up for the first
  /// of them to run out.
  private func refresh() {
    let current = now()
    let newest = pins.first?.messageId
    pins = held.filter { $0.isActive(at: current) }
    shown = pins.first?.messageId == newest ? min(shown, max(0, pins.count - 1)) : 0
    expiry?.cancel()
    guard let next = pins.map(\.until).filter({ $0 > 0 }).min() else { return }
    expiry = launchWithErrorHandling { [self] in
      try await Task.sleep(for: .milliseconds(next - current))
      refresh()
    }
  }
}
