import NyxDesignSystem
import NyxDomain
import NyxFoundation
import NyxL10n
import Observation

/// What the chat shows of its message selection. The ids stay out of `description`.
struct MessageSelectionState: Equatable, CustomStringConvertible {
  /// The selected messages, in the order they were selected.
  var selectedIds: [String] = []
  /// The delete sheet is up.
  var confirmingDelete = false
  /// The forward picker is up.
  var forwarding = false
  /// The sheet with the text of the one selected message is up.
  var selectingText = false
  /// The attachment that was pressed to start the selection, while the selection is its message
  /// alone.
  var pressedAttachmentId: String?
  /// What the export menu lists for the attachment Save and Share act on.
  var offeredExports: OfferedExports?

  /// The export actions of one attachment.
  struct OfferedExports: Equatable {
    let attachmentId: String
    let actions: [ExportAction]
  }

  /// The chat is in selection mode: checkmarks, the count in the top bar and the action bar.
  var isSelecting: Bool { !selectedIds.isEmpty }

  var count: Int { selectedIds.count }

  /// What the export menu lists for `item`; empty until it was asked about that item.
  func exports(of item: AttachmentUi?) -> [ExportAction] {
    guard let item, let offeredExports,
      KotlinText.equals(offeredExports.attachmentId, item.id)
    else { return [] }
    return offeredExports.actions
  }

  var description: String {
    "MessageSelectionState(count=\(count), confirmingDelete=\(confirmingDelete), forwarding=\(forwarding), selectingText=\(selectingText))"
  }
}

/// The message selection of one chat screen: a long press starts it, a tap adds or removes a
/// message, and it ends when the last message is deselected, an action is done or the user leaves
/// it.
///
/// It holds the ids only. What the selection allows depends on the messages, which the screen has,
/// and is decided by `MessageSelectionRules`. Delete runs here: the confirmation is the delete
/// sheet, and a delete for everyone that the repository refuses (a message that stopped being ours
/// to delete since it was selected) says so through `notices`.
@MainActor
@Observable
final class MessageSelectionViewModel {
  private(set) var state = MessageSelectionState()

  @ObservationIgnored private let conversationId: String
  @ObservationIgnored private let deleteMessages: DeleteMessagesUseCase
  @ObservationIgnored private let noticeSource = ViewModelEvents<L10nKey>()
  @ObservationIgnored private let log = NyxLog(.chat)

  init(conversationId: String, deleteMessages: DeleteMessagesUseCase) {
    self.conversationId = conversationId
    self.deleteMessages = deleteMessages
  }

  /// One-shot refusals; one raised while nobody listens is dropped.
  var notices: AsyncStream<L10nKey> { noticeSource.stream }

  /// A long press on `messageId`, or on its attachment `attachmentId`: it starts the selection.
  /// One press on a tile arrives twice, from the row and from the tile, in either order; the
  /// message is selected once and the attachment is kept.
  func start(_ messageId: String, attachmentId: String? = nil) {
    if state.selectedIds.isEmpty {
      state.selectedIds = [messageId]
    } else if state.count != 1 || !KotlinText.equals(state.selectedIds[0], messageId) {
      return
    }
    if let attachmentId { state.pressedAttachmentId = attachmentId }
  }

  /// A tap on `messageId` in selection: it joins the selection, or leaves it. The selection ends
  /// when its last message is deselected.
  func toggle(_ messageId: String) {
    state.pressedAttachmentId = nil
    if let index = state.selectedIds.firstIndex(where: { KotlinText.equals($0, messageId) }) {
      state.selectedIds.remove(at: index)
      if state.selectedIds.isEmpty { clear() }
    } else {
      state.selectedIds.append(messageId)
    }
  }

  /// Leaves selection mode and closes whatever it opened.
  func clear() {
    state = MessageSelectionState()
  }

  /// Drops what is selected and no longer in `visibleIds`: a message that expired or was deleted by
  /// its author while it was selected. The selection ends when nothing is left.
  func retain(_ visibleIds: Set<CodeUnitKey>) {
    let kept = state.selectedIds.filter { visibleIds.contains(CodeUnitKey($0)) }
    if kept.count == state.selectedIds.count { return }
    if kept.isEmpty {
      clear()
    } else {
      state.selectedIds = kept
      state.pressedAttachmentId = nil
    }
  }

  /// Asks what the export menu would list for `item`, the one Save and Share act on.
  func offerExports(
    of item: AttachmentUi?, asking offered: @MainActor (AttachmentUi) async -> [ExportAction]
  ) async {
    guard let item else {
      state.offeredExports = nil
      return
    }
    let actions = await offered(item)
    guard !Task.isCancelled, state.isSelecting else { return }
    state.offeredExports = .init(attachmentId: item.id, actions: actions)
  }

  /// "Save" or "Share" of `item`: the export path of its menu, with `action` chosen already, and
  /// selection mode ended.
  func export(
    _ action: ExportAction, of item: AttachmentUi?, through controller: AttachmentExportController
  ) {
    guard let item else { return }
    controller.open(item, preselected: action)
    clear()
  }

  /// The "Delete" action: opens the sheet that asks how.
  func askDelete() {
    if state.isSelecting { state.confirmingDelete = true }
  }

  func dismissDelete() {
    state.confirmingDelete = false
  }

  /// "Delete for me": the selected messages leave this phone only; one that must stay says so
  /// through `notices`.
  func deleteForMe() {
    guard let ids = takeSelection() else { return }
    Task {
      do {
        if try await deleteMessages.forMe(conversationId: conversationId, messageIds: ids).kept > 0
        {
          noticeSource.send(.messageDeleteKept)
        }
      } catch {
        log.error("Delete for me failed: \(errorTypeName(error))")
      }
    }
  }

  /// "Delete for everyone": all of the selection or none of it; a refusal is told through
  /// `notices`.
  func deleteForEveryone() {
    guard let ids = takeSelection() else { return }
    Task {
      do {
        if try await deleteMessages.forEveryone(conversationId: conversationId, messageIds: ids)
          == 0
        {
          noticeSource.send(.messageDeleteEveryoneRefused)
        }
      } catch {
        log.error("Delete for everyone failed: \(errorTypeName(error))")
        noticeSource.send(.messageDeleteEveryoneRefused)
      }
    }
  }

  /// "Forward": opens the picker.
  func openForward() {
    if state.isSelecting { state.forwarding = true }
  }

  func closeForward() {
    state.forwarding = false
  }

  /// "Select text": opens the sheet.
  func openSelectText() {
    if state.isSelecting { state.selectingText = true }
  }

  /// The ids to act on, in selection order, with selection mode ended; nil when nothing is
  /// selected.
  private func takeSelection() -> [String]? {
    let ids = state.selectedIds
    if ids.isEmpty { return nil }
    clear()
    return ids
  }
}
