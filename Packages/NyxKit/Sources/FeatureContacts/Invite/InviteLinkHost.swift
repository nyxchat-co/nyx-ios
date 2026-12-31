import NyxDesignSystem
import NyxL10n
import SwiftUI

/// The app's one place that asks "Add <name>?" for an invite link and runs what Add starts: the
/// shell puts it over every screen past the PIN, so a link opened from outside, or read from a QR
/// code, is asked about wherever the user is, as Signal and WhatsApp do.
///
/// `link` is the question to show now, nil while none waits or the user is not past the PIN. Add
/// starts the connection flow of a scan on `flow`, which has no camera; the flow's invite modal,
/// its "sent" notice, its wait for the connection and its errors go where the Scan tab sends them. Cancel, a tap on the scrim
/// and VoiceOver's escape forget the link.
public struct InviteLinkHost: View {
  let link: LinkConfirm?
  let flow: QrScanViewModel
  let confirmation: InviteLinkConfirmation
  let isAppLocked: Bool
  let showInviteModal: (String, @escaping @MainActor (String) async -> Void) -> Void
  let onInviteSent: () -> Void
  let onError: (QrScanError) -> Void

  public init(
    link: LinkConfirm?, flow: QrScanViewModel, confirmation: InviteLinkConfirmation,
    isAppLocked: Bool,
    showInviteModal: @escaping (String, @escaping @MainActor (String) async -> Void) -> Void,
    onInviteSent: @escaping () -> Void, onError: @escaping (QrScanError) -> Void
  ) {
    self.link = link
    self.flow = flow
    self.confirmation = confirmation
    self.isAppLocked = isAppLocked
    self.showInviteModal = showInviteModal
    self.onInviteSent = onInviteSent
    self.onError = onError
  }

  public var body: some View {
    ZStack {
      if let link {
        InviteLinkConfirmationModal(
          name: link.name,
          onConfirm: { [flow] in flow.onLinkConfirmed(link.name) },
          onDismiss: { [confirmation] in confirmation.dismiss() })
      }
    }
    .task { flow.followConnection() }
    .connectingNotice(flow.state.isConnecting)
    .onChange(
      of: InviteModalRequest(isRequested: flow.state.showInviteModal, isAppLocked: isAppLocked)
    ) { _, request in
      QrScanSection.followInviteModalRequest(
        request, viewModel: flow, showInviteModal: showInviteModal)
    }
    .onChange(of: flow.state.connectionFlowComplete) { _, isComplete in
      guard isComplete else { return }
      onInviteSent()
      flow.onConnectionFlowAcknowledged()
    }
    .onChange(of: flow.state.error) { _, error in
      guard let error else { return }
      onError(error)
      flow.onErrorDismissed()
    }
  }
}
