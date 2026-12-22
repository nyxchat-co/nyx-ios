import Foundation
import NyxDomain
import NyxFoundation
import NyxL10n
import Observation

/// The reactions of one chat screen: the ones held on its messages, the tap that sets or
/// takes back ours, and the sheet that names who reacted in a group: nyx-android's
/// `MessageReactionsViewModel`.
///
/// The write is the repository's and runs to its end even when the screen goes; a refusal, a
/// message that stopped taking reactions since the tap, is told through `notices`, as a key the
/// screen resolves in the user's language. Nothing starts in `init`: the screen calls
/// `onAppear()`, which starts the observation once.
@MainActor
@Observable
public final class MessageReactionsViewModel: BaseViewModel {
  /// The reactions on the chat's messages, oldest first.
  public private(set) var reactions: [MessageReaction] = []

  /// The local id of the message whose reactors the sheet names, nil while it is shut.
  public private(set) var reactorsOf: String?

  /// The emoji of the chip the sheet was opened from, nil for its first tab.
  public private(set) var reactorsEmoji: String?

  /// How often each emoji was sent as a reaction, which orders the quick bar and the picker's
  /// recent section.
  public private(set) var usage: [ReactionUsage] = []

  public let conversationId: String

  @ObservationIgnored private let observeReactionsUseCase: ObserveReactionsUseCase
  @ObservationIgnored private let reactToMessageUseCase:
    any UseCase<ReactToMessageParams, ReactionOutcome>
  @ObservationIgnored private let usageStore: (any ReactionUsageStore)?
  @ObservationIgnored private let now: @Sendable () -> Int64
  @ObservationIgnored private let noticeSource = ViewModelEvents<L10nKey>()
  @ObservationIgnored private var hasAppeared = false
  @ObservationIgnored private var cachedStrips:
    (ownDid: String?, strips: [String: ReactionStripUi])?

  public init(
    conversationId: String,
    observeReactionsUseCase: ObserveReactionsUseCase,
    reactToMessageUseCase: any UseCase<ReactToMessageParams, ReactionOutcome>,
    usageStore: (any ReactionUsageStore)? = nil,
    now: @escaping @Sendable () -> Int64 = { Int64(Date().timeIntervalSince1970 * 1_000) },
    globalErrorHandler: (any ErrorHandler)? = nil
  ) {
    self.usageStore = usageStore
    self.now = now
    self.conversationId = conversationId
    self.observeReactionsUseCase = observeReactionsUseCase
    self.reactToMessageUseCase = reactToMessageUseCase
    super.init(logCategory: .chat, globalErrorHandler: globalErrorHandler)
  }

  /// One-shot refusals, as keys. An event sent with no subscriber is dropped, so one raised while
  /// the screen is away does not surface late.
  public var notices: AsyncStream<L10nKey> { noticeSource.stream }

  public func onAppear() {
    guard !hasAppeared, !conversationId.isEmpty else { return }
    hasAppeared = true
    loadUsage()
    launchWithErrorHandling { [self] in
      for try await held in observeReactionsUseCase(conversationId: conversationId) {
        reactions = held
        cachedStrips = nil
      }
    }
  }

  /// The strip under each message, by its id. Grouped once for each change of the reactions and of
  /// `ownDid`, not on every evaluation of the screen.
  func strips(ownDid: String?) -> [String: ReactionStripUi] {
    // Read before the cache check: a hit that skipped it would drop the screen's dependency on
    // `reactions`, and a later change would not redraw it.
    let current = reactions
    if let cached = cachedStrips, cached.ownDid == ownDid { return cached.strips }
    let strips = reactionStripsOf(current, ownDid: ownDid)
    cachedStrips = (ownDid, strips)
    return strips
  }

  /// The six emoji of the quick bar.
  var quickBar: [String] { ReactionFrecency.bar(usage: usage, nowMs: now()) }

  /// The emoji of the picker's recent section, most used first.
  var recentEmoji: [String] { ReactionFrecency.pickerRecent(usage, nowMs: now()) }

  /// A tap on `emoji` under, or in the picker of, the message `messageId`: sets our reaction,
  /// replaces it, or takes it back when it is the one we hold.
  public func react(_ messageId: String, _ emoji: String) {
    launchWithErrorHandling { [self] in
      do {
        let outcome = try await reactToMessageUseCase(
          ReactToMessageParams(messageId: messageId, emoji: emoji))
        if outcome == .refused { noticeSource.send(.messageReactRefused) }
        if outcome == .set { recordUse(emoji) }
      } catch is CancellationError {
        throw CancellationError()
      } catch {
        log.error("Reaction failed: \(errorTypeName(error))")
        noticeSource.send(.messageReactRefused)
      }
    }
  }

  private func loadUsage() {
    guard let usageStore else { return }
    do {
      usage = try usageStore.load()
    } catch {
      log.error("Reaction usage unreadable: \(errorTypeName(error))")
    }
  }

  private func recordUse(_ emoji: String) {
    guard let usageStore else { return }
    // On what the store holds now: another screen of the same chat may have recorded since this
    // one loaded.
    usage = ReactionFrecency.recording(emoji, in: (try? usageStore.load()) ?? usage, nowMs: now())
    do {
      try usageStore.save(usage)
    } catch {
      log.error("Reaction usage not saved: \(errorTypeName(error))")
    }
  }

  /// Opens the sheet that names who reacted to `messageId`, on the tab of `emoji`, or the first.
  public func showReactors(_ messageId: String, emoji: String? = nil) {
    reactorsOf = messageId
    reactorsEmoji = emoji
  }

  public func dismissReactors() {
    reactorsOf = nil
    reactorsEmoji = nil
  }
}
