import NyxDomain
import Observation

/// What the paywall shows.
public struct SubscriptionUiState: Sendable, Equatable {
  public var status: SubscriptionStatus?
  public var offers: [SubscriptionOffer] = []
  public var selectedOfferId: String?
  public var isLoaded = false
  public var isWorking = false
  /// A line that stays on the screen while it is true.
  public var notice: SubscriptionNotice?
  /// What came of the person's last tap, said in a sheet over the screen so that nothing moves.
  public var answer: SubscriptionNotice?
  /// The account holds a subscription now: the paywall has nothing more to offer and closes.
  public var isDone = false
  /// A purchase waits for the store's approval: buying again is pointless.
  public var isPending = false
  /// The keys document is held: without it a paid month could not be issued.
  public var holdsKeys = false

  public init() {}

  /// A tap on buy waits for the keys document, over Tor for a while.
  public var waitsForKeys = false

  var selectedOffer: SubscriptionOffer? { offers.first { $0.id == selectedOfferId } }
}

/// What the paywall has to say.
public enum SubscriptionNotice: Sendable, Equatable {
  /// The store told no plans.
  case unavailable
  /// The store waits for an approval.
  case pending
  case failed
  case nothingToRestore
  /// The new plan takes over when the one held renews.
  case changesLater
}

/// The paywall: the store's own plans and prices, and the buying.
///
/// It decides nothing about sending: the status is what the store, the wallet and the issuer said.
@MainActor
@Observable
public final class SubscriptionViewModel: BaseViewModel {
  public private(set) var state = SubscriptionUiState()

  /// What the person tried to do when the screen opened.
  public let reason: PaywallReason

  private let service: any SubscriptionService
  private let offerSeen: @MainActor () -> Void

  private let storeMissed: @MainActor () -> Void
  private let loadDeadline: Duration
  private let keysRetry: Duration
  private let keysWait: Duration
  private let offersRetry: Duration
  @ObservationIgnored private var loadJob: Task<Void, Never>?
  @ObservationIgnored private var keysJob: Task<Void, Never>?
  @ObservationIgnored private var offersJob: Task<Void, Never>?
  @ObservationIgnored private var isRunning = false
  /// The person left: no timer or late answer may act after that.
  @ObservationIgnored private var isClosed = false

  public init(
    service: any SubscriptionService, reason: PaywallReason = .settings,
    loadDeadline: Duration = .seconds(8), keysRetry: Duration = .seconds(5),
    keysWait: Duration = .seconds(170), offersRetry: Duration = .seconds(10),
    offerSeen: @escaping @MainActor () -> Void = {},
    storeMissed: @escaping @MainActor () -> Void = {},
    globalErrorHandler: (any ErrorHandler)? = nil
  ) {
    self.service = service
    self.reason = reason
    self.loadDeadline = loadDeadline
    self.keysRetry = keysRetry
    self.keysWait = keysWait
    self.offersRetry = offersRetry
    self.offerSeen = offerSeen
    self.storeMissed = storeMissed
    super.init(logCategory: .settings, globalErrorHandler: globalErrorHandler)
  }

  /// The setup step with the store out of reach: a modal over the screen says so. Only the plans
  /// arriving or Continue close it; Settings says it in the screen.
  public var showsStoreUnavailable: Bool {
    reason == .setup && state.notice == .unavailable && state.offers.isEmpty
      && state.status?.isLinked != true && !state.isDone
  }

  /// The store out of reach on the screen opened after setup: a card at the top says so while the
  /// store is asked again.
  public var showsStoreUnavailableCard: Bool {
    reason != .setup && state.notice == .unavailable && state.offers.isEmpty
      && state.status?.isLinked != true
  }

  /// The screen has appeared: reads the status and what is sold within the deadline, and keeps
  /// asking for the keys until they are held, without holding the screen back.
  public func onAppear() {
    guard loadJob == nil else { return }
    isClosed = false
    loadJob = launchWithErrorHandling { [self] in
      let loaded = await loadWithinDeadline()
      guard !Task.isCancelled, !isClosed else { return }
      state.isLoaded = true
      guard let (status, offers) = loaded else {
        state.notice = .unavailable
        askForOffersAgain()
        if showsStoreUnavailableCard { storeMissed() }
        return
      }
      apply(status: status, offers: offers)
      // Of the status as shown, which may keep a used up line the one just read has not
      if !state.isDone && offers.isEmpty && !status.isLinked && !showsUsedUp {
        state.notice = .unavailable
        askForOffersAgain()
      }
      if showsStoreUnavailableCard { storeMissed() }
      markSeenWhenDrawn()
    }
    keysJob = launchWithErrorHandling { [self] in
      while !Task.isCancelled && !isClosed {
        await service.prepare()
        let status = await service.status()
        guard !Task.isCancelled, !isClosed else { return }
        state.holdsKeys = status.canBuy
        if status.canBuy || status.isLinked { return }
        try await Task.sleep(for: keysRetry)
      }
    }
  }

  /// The screen is gone, for a lock or a push: the waits stop with it.
  public func onDisappear() {
    loadJob?.cancel()
    keysJob?.cancel()
    offersJob?.cancel()
    loadJob = nil
    keysJob = nil
    offersJob = nil
  }

  /// "Continue free" answers the offer, even before the plans were drawn: Home does not ask again.
  /// With the store out of reach there was nothing to answer, so Home offers the plans later.
  public func onContinueFree() {
    if state.notice != .unavailable { offerSeen() } else { storeMissed() }
    onLeave()
  }

  /// The screen is left: nothing it was waiting for may act after this.
  public func onLeave() {
    isClosed = true
    onDisappear()
  }

  /// Reads the status again each time it may have changed, while the screen shows: an approval
  /// the store waited for arrives like this.
  public func followSubscription() async {
    for await _ in service.changes() {
      await reload()
      if state.isDone { state.notice = nil }
    }
  }

  /// The status and the plans, or nil when the deadline passed first. The reads run on tasks of
  /// their own, so a store that never answers cannot hold the screen back.
  private func loadWithinDeadline() async -> (SubscriptionStatus, [SubscriptionOffer])? {
    let service = service
    let (answers, answer) = AsyncStream<(SubscriptionStatus, [SubscriptionOffer])?>.makeStream()
    let read = Task {
      answer.yield((await service.status(), await service.offers()))
      answer.finish()
    }
    let deadline = loadDeadline
    let timer = Task {
      guard (try? await Task.sleep(for: deadline)) != nil else { return }
      answer.yield(nil)
      answer.finish()
    }
    defer {
      read.cancel()
      timer.cancel()
    }
    var iterator = answers.makeAsyncIterator()
    return await iterator.next() ?? nil
  }

  public func onOfferSelected(_ id: String) {
    state.selectedOfferId = id
  }

  public func onBuy() {
    guard let id = state.selectedOfferId else { return }
    run { [self] in
      state.isWorking = true
      defer { state.isWorking = false }
      guard await keysArrive() else {
        if !isClosed { state.answer = .failed }
        return
      }
      switch await service.purchase(offerId: id) {
      case .purchased:
        // The App Store starts a smaller or shorter plan at the next renewal, with nothing to see
        // until then
        if reason == .change, await service.status().plan == state.status?.plan {
          state.answer = .changesLater
        } else {
          state.isDone = true
        }
      case .pending:
        state.notice = .pending
        state.isPending = true
      case .failed: state.answer = .failed
      case .cancelled: break
      }
      await reload()
    }
  }

  /// Waits for the keys the job of `onAppear()` asks for, so that the tap waits and not the button.
  private func keysArrive() async -> Bool {
    let deadline = ContinuousClock.now + keysWait
    state.waitsForKeys = !state.holdsKeys
    defer { state.waitsForKeys = false }
    while !state.holdsKeys, !isClosed, !Task.isCancelled, ContinuousClock.now < deadline {
      try? await Task.sleep(for: .milliseconds(100))
    }
    return state.holdsKeys && !isClosed
  }

  public func onRestore() {
    run { [self] in
      state.isWorking = true
      defer { state.isWorking = false }
      let result = await service.restore()
      await reload()
      guard !state.isDone else { return }
      switch result {
      case .restored: break
      case .nothing: state.answer = .nothingToRestore
      case .unreachable: state.answer = .unavailable
      }
    }
  }

  /// The App Store's own sheet for an offer code; a plan it gave is read when the session has it.
  public func onRedeemStoreCode() {
    run { [self] in
      await service.redeemStoreCode()
      await reload()
    }
  }

  public func onAnswerDismissed() {
    if state.answer == .changesLater { state.isDone = true }
    state.answer = nil
  }

  /// A code was typed and the issuer answered: one it took is a subscription.
  func onCodeRedeemed(_ result: RedeemResult) {
    if result == .accepted { state.isDone = true }
  }

  /// One action at a time; a tap during another is dropped.
  private func run(_ action: @escaping @MainActor () async -> Void) {
    guard !isRunning else { return }
    isRunning = true
    launchWithErrorHandling { [self] in
      defer { isRunning = false }
      await action()
    }
  }

  /// The store told no plans, or not in time: it is asked again now and then while the screen
  /// shows, so the plans appear once it answers. Each try has the deadline of the first load, so
  /// a store call that hangs does not stop the later ones. A status that comes late may close the
  /// screen, and a linked device buys nothing, so the asking ends there.
  private func askForOffersAgain() {
    offersJob?.cancel()
    offersJob = Task { [weak self, offersRetry] in
      while !Task.isCancelled {
        guard (try? await Task.sleep(for: offersRetry)) != nil, let self, !self.isClosed
        else { return }
        let loaded = await self.loadWithinDeadline()
        guard !Task.isCancelled, !self.isClosed else { return }
        guard let (status, offers) = loaded else { continue }
        self.apply(status: status, offers: offers)
        if self.state.isDone { return }
        if status.isLinked || self.showsUsedUp {
          self.state.notice = nil
          return
        }
        if !self.state.offers.isEmpty {
          self.markSeenWhenDrawn()
          return
        }
      }
    }
  }

  /// Plans drawn for a main device answer the offer, as Home need not open it again.
  private func markSeenWhenDrawn() {
    guard !state.isDone, state.status?.isLinked == false, !state.offers.isEmpty,
      reason != .change
    else { return }
    offerSeen()
  }

  private func reload() async {
    let status = await service.status()
    let offers = await service.offers()
    guard !isClosed else { return }
    apply(status: status, offers: offers)
  }

  private func apply(status: SubscriptionStatus, offers: [SubscriptionOffer]) {
    let status = keepingLine(status)
    state.status = status
    let isChange = reason == .change
    // A used up month keeps the paywall open, as only it says why a call or a chat is refused
    let holds =
      status.tier == .active && !status.canSubscribe && status.monthUsedUpUntil == nil
    // The setup step and the arrival offer exist for a person with nothing; once something is
    // held, or the account ended, they have nothing to say
    let nothingToOffer = (reason == .setup || reason == .arrival) && !status.wantsOffer
    if isChange ? !status.canChangePlan : (holds || nothingToOffer) { state.isDone = true }
    let offers = isChange ? offers.filter { $0.plan != status.plan } : offers
    if !offers.isEmpty && state.notice == .unavailable { state.notice = nil }
    state.offers = sellsNone(status) ? [] : offers
    // The yearly plan, the first of the list, is the one the screen starts on
    if state.selectedOffer == nil { state.selectedOfferId = state.offers.first?.id }
  }

  /// A restore forgets the used up month before the issuer has answered it again: a store plan's
  /// line stays until a batch or that answer is there.
  private func keepingLine(_ status: SubscriptionStatus) -> SubscriptionStatus {
    guard let shown = state.status, sellsNone(shown), status.enforced, status.tier == .active,
      !status.canSubscribe, !status.isLinked, !status.hasBatch, !status.isMonthRemembered
    else { return status }
    var kept = status
    kept.monthUsedUpUntil = shown.monthUsedUpUntil
    return kept
  }

  /// `sellsNone` of the status on the screen.
  private var showsUsedUp: Bool { state.status.map(sellsNone) ?? false }

  /// A store plan whose month is used up: the issuer knows every plan of the group as the same
  /// credential, so buying another would give no batch. Changing the plan stays offered.
  private func sellsNone(_ status: SubscriptionStatus) -> Bool {
    reason != .change && status.monthUsedUpUntil != nil && !status.canSubscribe
  }
}
