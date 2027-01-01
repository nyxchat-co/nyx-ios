import NyxDesignSystem
import NyxDomain
import NyxL10n
import SwiftUI

/// What the banner under the chat header says, if anything: nyx-android's `ChatStatusBanner`
/// branches. A pending whistle, a closed one, a group we left and one whose creator removed us
/// each explain the disabled or missing composer below, and so does a connection the other person
/// has not accepted, waiting or expired, and a chat a linked device cannot write in yet.
enum ChatStatusBannerContent: Hashable, Sendable {
  /// "Waiting for them to accept your invitation": the neutral tone.
  case connectionWaiting
  /// The invitation outlived its lifetime without an accept: the neutral tone.
  case connectionExpired
  /// "The organisation is busy right now": the open is tried again at `retryAt` (epoch ms), the
  /// neutral tone.
  case whistleBusy(retryAt: Int64)
  /// "Connecting through Tor": a message of the whistle is saved and waits for Tor, the neutral
  /// tone.
  case whistleWaitingForTor
  /// The same, once the wait has gone on for minutes: the banner offers the Tor settings.
  case whistleTorStalled
  /// "Waiting for the organisation to accept": the neutral tone.
  case whistlePending
  /// The whistle was closed: the neutral tone.
  case whistleClosed
  /// We left the group: the neutral tone.
  case groupLeft
  /// The group's creator removed us: the neutral tone.
  case groupRemoved
  /// A linked device has no DID of its own in the chat and gets none by itself: the neutral tone.
  case chatNotSetUp
  /// The same for a chat made after the link, which waits for its turn: the neutral tone.
  case chatBeingSetUp
  /// One of `chatNotSetUp` that can be asked for, from the chat's options: the neutral tone.
  case chatUseHere
  /// One the person asked for a moment ago: the neutral tone.
  case chatSettingUp
  /// One asked for that the main device has not answered: the neutral tone.
  case chatFinishOnPhone

  /// The banner for these flags, in Android's order: a connection that is waiting or expired
  /// first, then a pending whistle, then a closed one, then a group we left, which says we were
  /// removed when the creator removed us, then a chat that is not set up on this device. Nil for
  /// an active chat, which shows none.
  init?(
    isWhistlePending: Bool, isWhistleClosed: Bool, isGroupLeft: Bool, isGroupRemoved: Bool = false,
    pendingConnection: PendingConnectionState? = nil,
    isWhistleWaitingForTor: Bool = false, isWhistleTorStalled: Bool = false,
    whistleBusyRetryAt: Int64? = nil, chatSetup: ChatSetup? = nil, chatSetupOffered: Bool = false
  ) {
    if pendingConnection == .waiting {
      self = .connectionWaiting
    } else if pendingConnection == .expired {
      self = .connectionExpired
    } else if let whistleBusyRetryAt {
      // A busy organisation explains why nothing has gone yet, so it comes before the plain
      // "waiting for the organisation" text
      self = .whistleBusy(retryAt: whistleBusyRetryAt)
    } else if isWhistleWaitingForTor && !isWhistleClosed {
      // A Tor that is not ready explains why nothing has gone yet, so it comes before the plain
      // "waiting for the organisation" text
      self = isWhistleTorStalled ? .whistleTorStalled : .whistleWaitingForTor
    } else if isWhistlePending {
      self = .whistlePending
    } else if isWhistleClosed {
      self = .whistleClosed
    } else if isGroupLeft {
      self = isGroupRemoved ? .groupRemoved : .groupLeft
    } else if let chatSetup {
      self = ChatStatusBannerContent(setup: chatSetup, offered: chatSetupOffered)
    } else {
      return nil
    }
  }

  /// The banner for `state`'s conversation, as the chat screen draws it.
  init?(state: ChatUiState) {
    self.init(
      isWhistlePending: state.isWhistlePending, isWhistleClosed: state.isWhistleClosed,
      isGroupLeft: state.isGroupLeft, isGroupRemoved: state.isGroupRemoved,
      pendingConnection: state.pendingConnection,
      isWhistleWaitingForTor: state.isWhistleWaitingForTor,
      isWhistleTorStalled: state.isWhistleTorStalled,
      whistleBusyRetryAt: state.whistleBusyRetryAt,
      // A blocked contact's chat says that, and nothing of this
      chatSetup: state.isBlocked ? nil : state.chatSetup,
      chatSetupOffered: state.chatSetupOffered)
  }

  /// The banner of a chat that is not set up; with `offered` one nothing is being done for names
  /// the way to ask for it.
  init(setup: ChatSetup, offered: Bool) {
    self =
      switch setup {
      case .notSetUp: offered ? .chatUseHere : .chatNotSetUp
      case .beingSetUp: .chatBeingSetUp
      case .settingUp: .chatSettingUp
      case .waitingForMain: .chatFinishOnPhone
      }
  }

  var messageKey: L10nKey {
    switch self {
    case .connectionWaiting: .connectionWaitingBanner
    case .connectionExpired: .connectionExpiredBanner
    case .whistleBusy: .whistlesBusyBanner
    case .whistleWaitingForTor, .whistleTorStalled: .whistlesWaitingForTorBanner
    case .whistlePending: .whistlesPendingBanner
    case .whistleClosed: .whistlesClosedBanner
    case .groupLeft: .groupLeftBanner
    case .groupRemoved: .groupRemovedBanner
    case .chatNotSetUp: .linkedChatNotSetUp
    case .chatBeingSetUp: .linkedChatBeingSetUp
    case .chatUseHere: .linkedChatUseHereLine
    case .chatSettingUp: .linkedChatSettingUp
    case .chatFinishOnPhone: .linkedChatFinishOnPhone
    }
  }

  /// What the banner says.
  var message: String {
    guard case .whistleBusy(let retryAt) = self else { return L10n.string(messageKey) }
    let time = Date(timeIntervalSince1970: Double(retryAt) / 1_000)
      .formatted(Date.FormatStyle(date: .omitted, time: .shortened, locale: L10n.locale))
    return L10n.string(messageKey, time)
  }

  /// Whether the banner takes `WhistleBannerTone.ERROR`: none does, each is a state, not a
  /// failure.
  var isError: Bool { false }

  /// Whether the banner carries the way to the Tor settings: only a wait that has gone on for
  /// minutes offers one.
  var offersTorSettings: Bool { self == .whistleTorStalled }
}

/// The trailing action of a status banner: `label`, and what a tap on it does.
public struct ChatStatusBannerAction {
  public let label: String
  public let onClick: () -> Void

  public init(label: String, onClick: @escaping () -> Void) {
    self.label = label
    self.onClick = onClick
  }
}

/// Draws a status banner: S12.9's `WhistleBanner`, which takes the message, the error tone and an
/// optional action.
public typealias ChatStatusBannerView =
  @MainActor (_ message: String, _ isError: Bool, _ action: ChatStatusBannerAction?) -> AnyView

/// The status banner under the chat header.
///
/// The banner itself is S12.9's `WhistleBanner`, which the screen is handed as `banner` (the app
/// always hands it, `AppShell.chatScreenSlots(_:)`). Without one, as in previews, the message is
/// drawn as a plain line in the tone's color, so the reason for the missing composer is still read.
struct ChatStatusBanner: View {
  let content: ChatStatusBannerContent?
  var banner: ChatStatusBannerView?
  let onOpenTorSettings: () -> Void

  @Environment(\.nyxTheme) private var theme

  var body: some View {
    if let content {
      let message = content.message
      if let banner {
        // Opaque: the wash of the banner is mixed over the chat background, not the wallpaper
        banner(message, content.isError, action(of: content))
          .background(theme.colors.background.color)
      } else {
        Text(message)
          .nyxTextStyle(NyxTypography.bodySmall)
          .foregroundStyle(
            content.isError ? theme.colors.errorText : theme.colorScheme.onBackground
          )
          .frame(maxWidth: .infinity, alignment: .leading)
          .padding(.horizontal, NyxDimensions.contentPaddingHorizontal)
          .padding(.vertical, NyxDimensions.spacingSmall)
      }
    }
  }

  private func action(of content: ChatStatusBannerContent) -> ChatStatusBannerAction? {
    guard content.offersTorSettings else { return nil }
    return ChatStatusBannerAction(label: L10n.string(.torBannerAction), onClick: onOpenTorSettings)
  }
}
