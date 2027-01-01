import NyxDomain
import NyxFoundation
import NyxL10n
import Observation

/// What a list shows of its selection: nyx-android's `ConversationSelectionState`. Conversation ids
/// stay out of the description.
///
/// `fromSheet` marks a selection made only to run one action on a single row from the sheet of a
/// recent contact: the list does not enter selection mode for it (`isSelecting`).
public struct ConversationSelectionState: Hashable, Sendable, CustomStringConvertible {
  public var selectedIds: Set<String> = []
  public var actions: [ConversationAction] = []
  /// The destructive action waiting for its one confirmation, for the whole selection.
  public var pendingConfirmation: ConversationAction?
  /// The sheet that asks the secret code is up, for a hide or for a hidden note to self.
  public var awaitingCode = false
  /// The mute sheet is up, to say how long the selection is muted for.
  public var awaitingMuteDuration = false
  /// A hide or a hidden note was asked, the PIN passed and no secret code exists yet: the sheet
  /// that sets one is up.
  public var awaitingNewCode = false
  public var newCodeError: SecretCodeError?
  public var fromSheet = false
  /// The type and status of the one selected row, which words its confirmation; nil for several.
  public var soleType: ConversationType?
  public var soleStatus: ConversationStatus?
  /// The name of the one selected row, which words the "also delete for ..." choice; nil for several.
  public var soleName: String?
  /// At least one selected row has another side a delete can ask to delete too (`DeleteReach`).
  public var deleteReachesOtherSide = false
  /// The name of the whistle whose organisation could not be asked, while the dialog that says so
  /// is up.
  public var unreachableName: String?
  /// A delete that waits for an organisation is running: a spinner covers the screen until it ends.
  public var isErasing = false
  /// The delete that waits is of one group we are the admin of: who takes over, as leaving asks.
  public var successors: SuccessorChoice?
  /// The delete that waits is of several chats, with a group we are the admin of among them.
  public var passesAdminOn = false

  public init() {}

  public var hasUnreachable: Bool { unreachableName != nil }

  /// The list is in selection mode: checkmarks, the count in the top bar and the action bar.
  public var isSelecting: Bool { !selectedIds.isEmpty && !fromSheet }

  public var count: Int { selectedIds.count }

  /// A dialog is up, which the host screen counts as a modal for its blur.
  public var hasDialog: Bool {
    pendingConfirmation != nil || awaitingNewCode || awaitingCode || awaitingMuteDuration
      || hasUnreachable || isErasing
  }

  public var description: String {
    "ConversationSelectionState(count: \(count), actions: \(actions), "
      + "pending: \(String(describing: pendingConfirmation)), awaitingCode: \(awaitingCode), "
      + "awaitingNewCode: \(awaitingNewCode), newCodeError: \(String(describing: newCodeError)), "
      + "fromSheet: \(fromSheet), soleType: \(String(describing: soleType)))"
  }
}

/// The multi-select of the chat list, the Whistles list and the hidden list: nyx-android's
/// `ConversationSelection`. A long press enters it with that row selected, a tap toggles,
/// deselecting the last row leaves it. The actions it offers are `ConversationActions.available`
/// for the rows selected; destructive ones ask one confirmation for the whole selection. Every
/// action that finishes leaves selection mode.
///
/// Hide asks the secret code (`askCode(onRight:)`). With no code set it asks the PIN instead,
/// followed by the sheet that sets one, and the code and the first hide are one transaction
/// (`SetHiddenCodeUseCase`). A wrong code and a dismissed sheet end the same way: nothing runs and
/// nothing is said.
///
/// Bulk writes and the confirmed deletes and closes run in jobs of their own, which the list going
/// away does not cancel, so leaving the list (Back from the hidden list, the app lock) does not
/// stop them half-way; `idle()` waits for them.
@MainActor
@Observable
public final class ConversationSelection {
  public private(set) var state = ConversationSelectionState()

  /// The PIN prompt that comes before the first secret code; the host draws it with
  /// `.pinStepUp(_:subtitle:)`.
  @ObservationIgnored public let stepUp: PinStepUpPrompt

  @ObservationIgnored private let inHiddenList: Bool
  @ObservationIgnored private let deleteConversation:
    any UseCase<DeleteConversationUseCase.Params, DeleteConversationUseCase.Result>
  @ObservationIgnored private let closeWhistle: @Sendable (String) async -> AppResult<Void>
  @ObservationIgnored private let change: ChangeConversationsUseCase
  @ObservationIgnored private let askSuccessor: any UseCase<String, SuccessorChoice?>
  @ObservationIgnored private let isHiddenCodeSet: any NoParamsUseCase<Bool>
  @ObservationIgnored private let setHiddenCode: any UseCase<SetHiddenCodeUseCase.Params, Void>
  @ObservationIgnored private let matchHiddenCode: any UseCase<String, Bool>
  @ObservationIgnored private let errorHandler: (any ErrorHandler)?
  @ObservationIgnored private let spread: @Sendable ([String]) async -> Void
  @ObservationIgnored private let notReady: @Sendable () -> AsyncStream<Set<String>>
  /// The chats a linked device cannot write in yet: a delete there is of this device's copy only.
  @ObservationIgnored private var unready: Set<String> = []
  /// Follows them while rows are selected.
  @ObservationIgnored private var unreadyFollow: Task<Void, Never>?
  @ObservationIgnored private let log: NyxLog

  /// The selected rows in the order they were selected, which the bulk writes keep.
  @ObservationIgnored private var selected: [Conversation] = []
  @ObservationIgnored private var fromSheet = false
  /// The whistle a delete for everyone could not ask, kept while its dialog is up.
  @ObservationIgnored private var unreachable: Conversation?
  /// The ids a hide was asked for, kept while the sheet for a new code is up.
  @ObservationIgnored private var pendingHide: [String] = []
  /// What runs once the new code is saved, for a hidden note asked while no code existed.
  @ObservationIgnored private var afterNewCode: (() -> Void)?
  @ObservationIgnored private var isSavingCode = false
  /// What the right code runs, while the sheet that asks for it is up.
  @ObservationIgnored private var onRightCode: (() -> Void)?
  /// The check of the code just typed; leaving the selection or closing the sheet cancels it.
  @ObservationIgnored private var codeCheck: Task<Void, Never>?
  @ObservationIgnored private var jobs: [Task<Void, Never>] = []

  public init(
    inHiddenList: Bool = false,
    deleteConversation: any UseCase<
      DeleteConversationUseCase.Params, DeleteConversationUseCase.Result
    >,
    closeWhistle: @escaping @Sendable (String) async -> AppResult<Void>,
    change: ChangeConversationsUseCase,
    askSuccessor: any UseCase<String, SuccessorChoice?>,
    isHiddenCodeSet: any NoParamsUseCase<Bool>,
    setHiddenCode: any UseCase<SetHiddenCodeUseCase.Params, Void>,
    matchHiddenCode: any UseCase<String, Bool>,
    stepUp: PinStepUpPrompt,
    notReady: @escaping @Sendable () -> AsyncStream<Set<String>>,
    errorHandler: (any ErrorHandler)? = nil,
    spread: @escaping @Sendable ([String]) async -> Void = { _ in },
    log: NyxLog = NyxLog(.chat)
  ) {
    self.inHiddenList = inHiddenList
    self.deleteConversation = deleteConversation
    self.closeWhistle = closeWhistle
    self.change = change
    self.askSuccessor = askSuccessor
    self.isHiddenCodeSet = isHiddenCodeSet
    self.setHiddenCode = setHiddenCode
    self.matchHiddenCode = matchHiddenCode
    self.stepUp = stepUp
    self.notReady = notReady
    self.errorHandler = errorHandler
    self.spread = spread
    self.log = log
  }

  /// Waits for every job started so far, and for the ones those start: the bulk writes, the
  /// confirmed deletes and closes, the check of a typed code and the save of a new one.
  public func idle() async {
    var next = 0
    while next < jobs.count {
      await jobs[next].value
      next += 1
    }
  }

  /// The list's rows changed: a selected row that is gone leaves the selection, the others are
  /// refreshed.
  public func onRowsChanged(_ rows: [Conversation]) {
    guard !selected.isEmpty, !fromSheet else { return }
    let byId = Dictionary(rows.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
    let refreshed = selected.compactMap { byId[$0.id] }
    if refreshed.isEmpty {
      exit()
    } else {
      selected = refreshed
      publish()
    }
  }

  /// A long press: enters selection mode with `conversation` selected, or toggles it when already
  /// in it.
  public func onLongPress(_ conversation: Conversation) {
    toggle(conversation)
  }

  /// A tap on a row. True when it was taken as a toggle because the list is in selection mode.
  @discardableResult
  public func onRowTap(_ conversation: Conversation) -> Bool {
    guard state.isSelecting else { return false }
    toggle(conversation)
    return true
  }

  /// Selects every row of `rows`.
  public func selectAll(_ rows: [Conversation]) {
    guard !rows.isEmpty else { return }
    fromSheet = false
    var seen = Set<String>()
    selected = rows.filter { seen.insert($0.id).inserted }
    publish()
  }

  /// Leaves selection mode and drops everything pending.
  public func exit() {
    selected = []
    unreadyFollow?.cancel()
    unreadyFollow = nil
    fromSheet = false
    pendingHide = []
    afterNewCode = nil
    isSavingCode = false
    onRightCode = nil
    codeCheck?.cancel()
    codeCheck = nil
    state = ConversationSelectionState()
  }

  /// Runs `action` on the selection, or asks its confirmation first when it is destructive.
  public func onAction(_ action: ConversationAction) {
    let targets = selected
    guard !targets.isEmpty, state.actions.contains(action) else { return }
    switch action {
    case .delete:
      confirmDelete(targets)
    case .closeWhistle:
      state.pendingConfirmation = action
    case .hide:
      startHide(targets.map(\.id))
    case .mute:
      state.awaitingMuteDuration = true
    default:
      let ids = targets.map(\.id)
      exit()
      launch { [self] in
        do {
          try await runBulk(action, ids)
        } catch {
          log.warning("A conversation action failed: \(errorTypeName(error))")
          tellFailed(.errorConversationUpdateFailed)
        }
      }
    }
  }

  /// Asks the delete's confirmation, and then looks at the groups we are in among `targets`: one
  /// such group alone that we are the admin of asks who takes over, and among several the dialog says
  /// what becomes of it. Confirmed before that is read, the group goes to the member who has been in
  /// it the longest, who is the one the choice would have shown picked.
  private func confirmDelete(_ targets: [Conversation]) {
    state.pendingConfirmation = .delete
    let groups = targets.filter {
      $0.type == .group && $0.status == .active && !unready.contains($0.id)
    }
    guard !groups.isEmpty else { return }
    let asked = state.selectedIds
    launch { [self] in
      var choice: SuccessorChoice?
      do {
        for group in groups {
          choice = try await askSuccessor(group.id)
          if choice != nil { break }
        }
      } catch {
        log.warning("The admin of a group could not be read: \(errorTypeName(error))")
      }
      // Nothing is added to a question that was answered, dropped or asked of other chats meanwhile
      guard let choice, state.pendingConfirmation == .delete, state.selectedIds == asked else {
        return
      }
      if targets.count == 1 {
        state.successors = choice
      } else {
        state.passesAdminOn = true
      }
    }
  }

  /// The member picked to take over the group whose chat is being deleted.
  public func onSuccessorChosen(_ memberGroupDid: String) {
    state.successors?.chosen = memberGroupDid
  }

  /// One action on a single row, for the sheet of a recent contact: the same rules and the same
  /// confirmation.
  public func actOn(_ conversation: Conversation, _ action: ConversationAction) {
    fromSheet = true
    selected = [conversation]
    publish()
    onAction(action)
  }

  /// The mute sheet's choice: mutes every selected row for `duration`.
  public func onMuteDuration(_ duration: MuteDuration) {
    let ids = selected.map(\.id)
    exit()
    launch { [self] in
      do {
        try await change.mute(ids, for: duration)
      } catch {
        log.warning("A conversation action failed: \(errorTypeName(error))")
        tellFailed(.errorConversationUpdateFailed)
      }
    }
  }

  /// The mute sheet was dismissed: nothing is muted.
  public func onMuteDismissed() {
    if fromSheet {
      exit()
    } else {
      state.awaitingMuteDuration = false
    }
  }

  /// The one confirmation was given: deletes or closes every selected row, one conversation at a
  /// time. `alsoOnOtherSide` asks the other side of each row that has one to delete too.
  public func onConfirm(alsoOnOtherSide: Bool = false) {
    guard let action = state.pendingConfirmation else { return }
    let targets = selected
    // Read before the selection ends, which stops following them and drops the choice
    let unready = unready
    let successor = state.successors?.chosen
    exit()
    launch { [self] in
      var failed = 0
      switch action {
      case .delete:
        state.isErasing = alsoOnOtherSide && targets.contains(where: Self.waitsForOrganisation)
        defer { state.isErasing = false }
        await spread(targets.map(\.id))
        for target in targets {
          let outcome = await deleteOne(
            target, alsoOnOtherSide: alsoOnOtherSide && !unready.contains(target.id),
            successor: successor)
          // Alone, an unreachable whistle asks the person what to do; among others it counts as a
          // failure
          if outcome == .unreachable && targets.count == 1 {
            askUnreachable(target)
          } else if outcome == .failed || outcome == .unreachable {
            failed += 1
          }
        }
      case .closeWhistle:
        for target in targets where target.type == .whistle && target.status != .closed {
          if !(await closeOne(target)) { failed += 1 }
        }
      default:
        break
      }
      // One line for the whole selection, however many of its rows failed
      if failed > 0 {
        tellFailed(action == .delete ? .errorConversationDeleteFailed : .errorWhistleCloseFailed)
      }
    }
  }

  /// The unreachable whistle's dialog: ask the organisation again.
  public func onRetryUnreachable() { deleteUnreachable(alsoOnOtherSide: true) }

  /// The unreachable whistle's dialog: delete on this phone only.
  public func onDeleteUnreachableLocally() { deleteUnreachable(alsoOnOtherSide: false) }

  /// The unreachable whistle's dialog was dismissed: nothing was deleted.
  public func onDismissUnreachable() {
    unreachable = nil
    state.unreachableName = nil
  }

  private func deleteUnreachable(alsoOnOtherSide: Bool) {
    guard let target = unreachable else { return }
    onDismissUnreachable()
    launch { [self] in
      state.isErasing = alsoOnOtherSide
      defer { state.isErasing = false }
      switch await deleteOne(target, alsoOnOtherSide: alsoOnOtherSide) {
      case .unreachable: askUnreachable(target)
      case .failed: tellFailed(.errorConversationDeleteFailed)
      case .done, .told: break
      }
    }
  }

  private func askUnreachable(_ conversation: Conversation) {
    unreachable = conversation
    state.unreachableName = conversation.displayName
  }

  /// The confirmation was dismissed: nothing runs, and the selection stays.
  public func onDismissConfirm() {
    if fromSheet {
      exit()
    } else {
      state.pendingConfirmation = nil
      state.successors = nil
      state.passesAdminOn = false
    }
  }

  /// Puts up the sheet that asks the secret code; `onRight` runs once, only when it is the right
  /// one. With no code set there is none to ask: the PIN and the sheet that sets a code come first,
  /// and `onRight` runs when the code is saved.
  public func askCode(onRight: @escaping () -> Void) {
    checkCodeSet(
      whenSet: { [self] in showCodeSheet(onRight) },
      whenNotSet: { [self] in askNewCode([], then: onRight) })
  }

  /// The code typed into the sheet. A wrong one closes it like a dismissal does; the answer of a
  /// sheet that was closed or left meanwhile is dropped.
  public func onCode(_ code: String) {
    guard let onRight = onRightCode, codeCheck == nil else { return }
    codeCheck = launch { [self] in
      let right = (try? await matchHiddenCode(code)) ?? false
      guard !Task.isCancelled else { return }
      codeCheck = nil
      if right {
        onRightCode = nil
        state.awaitingCode = false
        onRight()
      } else {
        onCodeDismissed()
      }
    }
  }

  /// The code sheet was dismissed, or the code was wrong: nothing runs.
  public func onCodeDismissed() {
    onRightCode = nil
    codeCheck?.cancel()
    codeCheck = nil
    if fromSheet {
      exit()
    } else {
      state.awaitingCode = false
    }
  }

  /// The two entries of a new secret code. A valid, equal pair is saved together with the first
  /// hide in one transaction; anything else sets `ConversationSelectionState.newCodeError`.
  public func onNewCode(_ code: String, repeat repeated: String) {
    guard state.awaitingNewCode, !isSavingCode else { return }
    guard HiddenCodePolicy.isValid(code) else { return failNewCode(.invalid) }
    guard KotlinText.equals(code, repeated) else { return failNewCode(.mismatch) }
    let ids = pendingHide
    isSavingCode = true
    launch { [self] in
      do {
        try await setHiddenCode(.init(code: code, hide: ids))
        let then = afterNewCode
        exit()
        then?()
      } catch is CancellationError {
        return
      } catch {
        isSavingCode = false
        failNewCode(.failed)
      }
    }
  }

  /// The sheet for a new code was dismissed: nothing is hidden and no code is set.
  public func onNewCodeDismissed() {
    pendingHide = []
    afterNewCode = nil
    if fromSheet {
      exit()
    } else {
      state.awaitingNewCode = false
      state.newCodeError = nil
    }
  }

  // MARK: Internals

  private func toggle(_ conversation: Conversation) {
    var next = fromSheet ? [] : selected
    fromSheet = false
    if let index = next.firstIndex(where: { $0.id == conversation.id }) {
      next.remove(at: index)
    } else {
      next.append(conversation)
    }
    if next.isEmpty {
      exit()
    } else {
      selected = next
      publish()
    }
  }

  private func publish() {
    state.selectedIds = Set(selected.map(\.id))
    state.actions = ConversationActions.available(selection: selected, inHiddenList: inHiddenList)
    state.fromSheet = fromSheet
    state.soleType = selected.count == 1 ? selected[0].type : nil
    state.soleName = selected.count == 1 ? selected[0].displayName : nil
    publishReach()
    followUnready()
  }

  private func publishReach() {
    // A group not set up here words its delete as one of the copy on this device
    state.soleStatus =
      selected.count == 1 && !unready.contains(selected[0].id) ? selected[0].status : nil
    state.deleteReachesOtherSide = selected.contains {
      !unready.contains($0.id) && DeleteReach.isOffered(for: $0)
    }
  }

  private func followUnready() {
    guard unreadyFollow == nil, !selected.isEmpty else { return }
    let stream = notReady()
    unreadyFollow = Task { [weak self] in
      for await next in stream {
        guard let self, !Task.isCancelled else { return }
        self.unready = next
        self.publishReach()
      }
    }
  }

  private func failNewCode(_ error: SecretCodeError) {
    state.newCodeError = error
  }

  private func startHide(_ ids: [String]) {
    checkCodeSet(
      whenSet: { [self] in showCodeSheet { [self] in hide(ids) } },
      whenNotSet: { [self] in askNewCode(ids, then: nil) })
  }

  private func showCodeSheet(_ onRight: @escaping () -> Void) {
    onRightCode = onRight
    state.awaitingCode = true
  }

  /// The PIN, then the sheet that sets the first code, which also hides `ids`.
  private func askNewCode(_ ids: [String], then: (() -> Void)?) {
    stepUp.require(
      onDismissed: { [self] in if fromSheet { exit() } },
      action: { [self] in
        pendingHide = ids
        afterNewCode = then
        state.awaitingNewCode = true
        state.newCodeError = nil
      })
  }

  private func checkCodeSet(
    whenSet: @escaping () -> Void, whenNotSet: @escaping () -> Void
  ) {
    launch { [self] in
      do {
        if try await isHiddenCodeSet() { whenSet() } else { whenNotSet() }
      } catch is CancellationError {
        return
      } catch {
        log.warning("A conversation action failed: \(errorTypeName(error))")
        tellFailed(.errorConversationUpdateFailed)
      }
    }
  }

  private func hide(_ ids: [String]) {
    launch { [self] in
      do {
        try await change.hide(ids, hidden: true)
        exit()
      } catch is CancellationError {
        return
      } catch {
        log.warning("A conversation action failed: \(errorTypeName(error))")
        tellFailed(.errorConversationUpdateFailed)
      }
    }
  }

  private func runBulk(_ action: ConversationAction, _ ids: [String]) async throws {
    switch action {
    case .pin: try await change.pin(ids, pinned: true)
    case .unpin: try await change.pin(ids, pinned: false)
    case .unmute: try await change.mute(ids, for: nil)
    case .archive: try await change.archive(ids, archived: true)
    case .unarchive: try await change.archive(ids, archived: false)
    case .markRead: try await change.markRead(ids)
    case .markUnread: try await change.markUnread(ids, unread: true)
    case .unhide: try await change.hide(ids, hidden: false)
    case .mute, .hide, .closeWhistle, .delete: break
    }
  }

  /// A delete for everyone of this row waits for its organisation's link, which can take a minute.
  private static func waitsForOrganisation(_ conversation: Conversation) -> Bool {
    conversation.type == .whistle && DeleteReach.isOffered(for: conversation)
  }

  /// `told`: not deleted, and the person has been told why, so the batch's own line does not count
  /// it.
  private enum DeleteOutcome { case done, failed, unreachable, told }

  /// Deletes one conversation, for everyone when `alsoOnOtherSide` and the row has another side. A
  /// whistle whose organisation could not be asked is deleted nowhere.
  private func deleteOne(
    _ conversation: Conversation, alsoOnOtherSide: Bool, successor: String? = nil
  ) async -> DeleteOutcome {
    do {
      let params = DeleteConversationUseCase.Params(
        conversationId: conversation.id, forEveryone: alsoOnOtherSide, successor: successor)
      switch try await deleteConversation(params) {
      case .success:
        log.debug("Conversation deleted")
        return .done
      case .adminOnMainDevice:
        tellFailed(.groupLeaveOnMain)
        return .told
      case .unreachable:
        log.warning("A whistle's organisation could not be asked to erase its thread")
        return .unreachable
      case .error(let errorType):
        log.warning("Failed to delete a conversation: \(errorType)")
        return .failed
      }
    } catch {
      log.warning("Failed to delete a conversation: \(errorTypeName(error))")
      return .failed
    }
  }

  /// Whether the whistle is closed.
  private func closeOne(_ conversation: Conversation) async -> Bool {
    switch await closeWhistle(conversation.id) {
    case .success:
      log.debug("Whistle closed")
      return true
    case .error:
      log.warning("Failed to close a whistle")
      return false
    case .loading:
      return true
    }
  }

  private func tellFailed(_ key: L10nKey) {
    errorHandler?.handleError(.actionFailed(messageKey: key.rawValue))
  }

  @discardableResult
  private func launch(_ body: @escaping @MainActor () async -> Void) -> Task<Void, Never> {
    let job = Task { await body() }
    jobs.append(job)
    return job
  }
}
