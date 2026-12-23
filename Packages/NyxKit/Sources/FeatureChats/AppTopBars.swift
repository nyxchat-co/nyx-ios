import NyxDesignSystem
import SwiftUI

/// The app-wide bars at the very top of the window, above every screen's header and below the
/// status bar: the "Phone is almost full" bar and the update bar of nyx-android's `AppContent`
/// column. They belong to no screen, so they look the same on all of them. Tapping the storage bar
/// calls `onOpenStorage`.
///
/// The storage bar's view model looks at the free space when the bars come on screen and when the
/// app comes back to the front, as Android's `LifecycleResumeEffect` does. The update bar's asks
/// for a newer build and follows the mediator's required update meanwhile.
public struct AppTopBars: View {
  @State private var lowSpaceBannerViewModel: LowSpaceBannerViewModel
  @State private var updateBannerViewModel: UpdateBannerViewModel
  @State private var subscriptionBannerViewModel: SubscriptionBannerViewModel
  @State private var plansBackBannerViewModel: PlansBackBannerViewModel
  private let onOpenStorage: () -> Void
  private let onOpenSubscription: () -> Void

  @Environment(\.scenePhase) private var scenePhase

  public init(
    lowSpaceBannerViewModel: LowSpaceBannerViewModel,
    updateBannerViewModel: UpdateBannerViewModel,
    subscriptionBannerViewModel: SubscriptionBannerViewModel,
    plansBackBannerViewModel: PlansBackBannerViewModel,
    onOpenStorage: @escaping () -> Void,
    onOpenSubscription: @escaping () -> Void
  ) {
    _lowSpaceBannerViewModel = State(initialValue: lowSpaceBannerViewModel)
    _updateBannerViewModel = State(initialValue: updateBannerViewModel)
    _subscriptionBannerViewModel = State(initialValue: subscriptionBannerViewModel)
    _plansBackBannerViewModel = State(initialValue: plansBackBannerViewModel)
    self.onOpenStorage = onOpenStorage
    self.onOpenSubscription = onOpenSubscription
  }

  public var body: some View {
    VStack(spacing: 0) {
      if let update = updateBannerViewModel.offer {
        UpdateBannerView(
          isUrgent: update.isUrgent, hasStorePage: updateBannerViewModel.hasStorePage,
          onUpdate: updateBannerViewModel.onUpdateTapped,
          onDismiss: updateBannerViewModel.onDismissed)
      }
      // Shows only while payment is enforced and the subscription has ended
      if subscriptionBannerViewModel.isShown {
        SubscriptionBannerView(
          onOpen: onOpenSubscription, onDismiss: subscriptionBannerViewModel.onDismissed)
      }
      // The store had no plans when the person met it, and has them now
      if plansBackBannerViewModel.isShown {
        PlansBackBannerView(
          onOpen: {
            plansBackBannerViewModel.onOpened()
            onOpenSubscription()
          },
          onDismiss: plansBackBannerViewModel.onDismissed)
      }
      // Shows only while the phone is almost full and the user has not dismissed it
      if let banner = lowSpaceBannerViewModel.banner {
        LowSpaceBannerView(
          banner: banner, onOpenStorage: onOpenStorage,
          onDismiss: lowSpaceBannerViewModel.onDismissed)
      }
    }
    .onAppear { lowSpaceBannerViewModel.refresh() }
    .onChange(of: scenePhase) { _, phase in
      if phase == .active {
        lowSpaceBannerViewModel.refresh()
        Task { await plansBackBannerViewModel.refresh() }
      }
    }
    .task { await updateBannerViewModel.observe() }
    .task { await subscriptionBannerViewModel.observe() }
    .task { await plansBackBannerViewModel.observe() }
  }
}
