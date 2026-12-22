import NyxDesignSystem
import NyxDomain
import NyxL10n
import Observation
import SwiftUI

/// The code a person types and what the issuer says to it.
@MainActor
@Observable
public final class RedeemCodeViewModel: BaseViewModel {
  public internal(set) var draft = ""
  public private(set) var isWorking = false

  /// Whether this build takes activation codes too. The App Store build takes a family code only: the
  /// plan it belongs to is sold in the app.
  private let takesActivation: Bool
  private let service: any SubscriptionService

  public init(
    service: any SubscriptionService, takesActivation: Bool,
    globalErrorHandler: (any ErrorHandler)? = nil
  ) {
    self.service = service
    self.takesActivation = takesActivation
    super.init(logCategory: .settings, globalErrorHandler: globalErrorHandler)
  }

  var title: String {
    L10n.string(takesActivation ? .redeemTitle : .subscriptionFamilyCodeTitle)
  }

  var fieldLabel: String {
    L10n.string(takesActivation ? .redeemField : .subscriptionFamilyCodeHint)
  }

  var canRedeem: Bool {
    !isWorking && !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
  }

  /// Shows the code to the issuer.
  func onRedeem(onResult: @escaping @MainActor (RedeemResult) -> Void) {
    guard canRedeem else { return }
    let code = draft
    isWorking = true
    launchWithErrorHandling { [self] in
      defer { isWorking = false }
      onResult(await service.redeem(code: code, kind: takesActivation ? .activation : .family))
    }
  }
}

/// The sheet where a code is typed.
struct RedeemCodeSheet: View {
  @Bindable var viewModel: RedeemCodeViewModel
  var onRedeemed: (RedeemResult) -> Void = { _ in }
  let onDismiss: () -> Void

  @Environment(\.inAppNotifier) private var notifier

  var body: some View {
    BottomSheetModal(title: viewModel.title, onDismiss: onDismiss) {
      VStack(spacing: NyxDimensions.spacingMedium) {
        GlassTextField(
          placeholder: viewModel.fieldLabel, text: $viewModel.draft, capitalization: .never,
          autocorrects: false, onSubmit: redeem)
        GlassButton(
          L10n.string(.redeemConfirm), size: .medium, fillsWidth: true,
          enabled: viewModel.canRedeem, icon: nil, fitsOneLine: true, action: redeem)
      }
    }
    .onDisappear { viewModel.draft = "" }
  }

  private func redeem() {
    viewModel.onRedeem { result in
      if let notice = SubscriptionCopy.redeemNotice(result) {
        notifier?.show(result == .refused ? .error : .info, notice)
      }
      guard result != .refused else { return }
      onDismiss()
      onRedeemed(result)
    }
  }
}
