import AVFoundation
import Foundation
import NyxDesignSystem
import NyxDomain
import NyxFoundation
import NyxL10n
import NyxProtocol
import Observation

/// Content shared into the chat from outside the app, and the picks held for the selection.
extension ChatViewModel {
  /// A share that waits for the conversation's gates to load.
  struct SharedInWait {
    var content: SharedContent
    var timeout: Task<Void, Never>?
  }

  /// What another app shared into this chat: the text becomes the draft, and the items enter the
  /// selection through the same two doors as the pickers, so the availability checks, the whistle
  /// gating and the whistle warnings at Send apply unchanged. Nothing is sent.
  ///
  /// A chat this linked device cannot write in yet takes none of it, so no stored draft is
  /// touched: the share is handed back to be placed elsewhere and the line of the chat says why.
  ///
  /// The gates need the conversation (and a whistle's record), which load after the chat opens, so
  /// this waits for them, up to `sharedInReadyTimeout`. Past that nothing is added, every item is
  /// handed back to the staging, and the composer says attachments are not available.
  ///
  /// The chat's view model is built while a view body runs, so nothing is changed before the job
  /// starts.
  public func onSharedIn(_ content: SharedContent) {
    if isCleared {
      discardPicks(content.media + content.documents)
      return
    }
    let id = nextSharedIn
    nextSharedIn += 1
    sharedInWaiting[id] = SharedInWait(content: content)
    let timeout = launchWithErrorHandling { [self] in
      deliverSharedInIfReady()
      guard sharedInWaiting[id] != nil else { return }
      try await clock.sleep(for: Self.sharedInReadyTimeout)
      guard let expired = sharedInWaiting.removeValue(forKey: id) else { return }
      // Until the row says what the conversation is, nothing goes in: a whistle thread read as a
      // direct chat would skip its record's checks and the composer's learning guard
      messageSource.send(.attachmentErrorNotAvailable)
      discardPicks(expired.content.media + expired.content.documents)
    }
    sharedInWaiting[id]?.timeout = timeout
  }

  /// Whether the conversation, whether it can be written in and, for a whistle, its record are
  /// known: what the checks of the pickers rest on.
  private var isReadyForSharedContent: Bool {
    guard state.conversation != nil, isChatSetupKnown else { return false }
    return !state.isWhistle || state.whistleAttachmentSupport != nil
  }

  /// Puts every waiting share into the composer once the gates are known; called where they can
  /// become known.
  func deliverSharedInIfReady() {
    guard !sharedInWaiting.isEmpty, isReadyForSharedContent else { return }
    let ready = sharedInWaiting.sorted { $0.key < $1.key }.map(\.value)
    sharedInWaiting = [:]
    for wait in ready {
      wait.timeout?.cancel()
      deliverSharedIn(wait.content)
    }
  }

  private func deliverSharedIn(_ content: SharedContent) {
    if let setup = state.chatSetup {
      messageSource.send(
        setup == .beingSetUp ? .linkedChatBeingSetUp : .linkedChatNotSetUp)
      if let handBackShare {
        handBackShare(content)
      } else {
        discardPicks(content.media + content.documents)
      }
      return
    }
    if let shared = content.text {
      state.messageInput =
        KotlinText.isBlank(state.messageInput) ? shared : state.messageInput + "\n" + shared
      state.messageTooLong = false
    }
    // A pick with nothing in it would end the "adding" of one that is under way
    if !content.media.isEmpty { addPicked(content.media, fromPhotoPicker: true) }
    if !content.documents.isEmpty { addPicked(content.documents, fromPhotoPicker: false) }
  }

  /// Reads `uris` for their kind and adds what the conversation takes to the selection. Each pick
  /// the selection does not take, or that comes once the chat is gone, is handed back to the
  /// staging, so its copy goes.
  func addPicked(_ uris: [String], fromPhotoPicker: Bool) {
    let picked = uris.filter { !KotlinText.isBlank($0) }
    if picked.isEmpty {
      // Staging brought nothing
      state.isAddingAttachments = false
      return
    }
    if isCleared {
      discardPicks(picked)
      return
    }
    // Before the launch, as Android's job sets it at once on Dispatchers.Main.immediate: from the
    // call on, Send stands where the mic does
    state.isAddingAttachments = true
    let read = nextPickRead
    nextPickRead += 1
    picksBeingRead[read] = picked
    launchWithErrorHandling { [self] in
      defer {
        state.isAddingAttachments = false
        // Too large, too long, not offered, not accepted, past the limit, refused for a voice
        // note, or not read at all; unless the chat going handed them back already
        if let unread = picksBeingRead.removeValue(forKey: read) {
          let held = Set(state.pendingAttachments.map { CodeUnitKey($0.sourceUri) })
          discardPicks(unread.filter { !held.contains(CodeUnitKey($0)) })
        }
      }
      let classified = try await classifyPickedAttachmentsUseCase(
        ClassifyPickedAttachmentsParams(uris: picked, fromPhotoPicker: fromPhotoPicker))
      let origin: AttachmentOrigin = fromPhotoPicker ? .photoPicker : .document
      if !classified.tooLarge.isEmpty { messageSource.send(.attachmentErrorTooLarge) }
      if !classified.tooLong.isEmpty { messageSource.send(.attachmentErrorTooLong) }
      // A video only where a peer receives one; the picker asks for none elsewhere
      let offered = classified.items.filter { $0.item.kind != .video || state.offersVideo }
      if offered.count < classified.items.count {
        messageSource.send(.attachmentErrorNotAvailable)
      }
      // A whistle thread takes only what its record receives, and a picture from the photo picker
      // only as a still photo: an animation keeps the size of the screen it was made on, so a
      // source sends one only through Files, with the document's warning
      let taken = offered.filter {
        whistleTakes($0.item.kind, fromPhotoPicker: fromPhotoPicker)
          && !(state.isWhistle && $0.animated)
      }
      if taken.count < offered.count { messageSource.send(.attachmentErrorNotAccepted) }
      addToSelection(
        taken.map { pick in
          PendingAttachment(
            sourceUri: pick.item.sourceUri, kind: pick.item.kind, origin: origin,
            displayName: pick.displayName, size: pick.size, animated: pick.animated)
        })
    }
  }

  /// Whether a pick of `kind` joins the selection in this conversation: anything outside a whistle
  /// thread; there, a photo from the photo picker while the thread receives images, and a document
  /// from Files while it receives files.
  private func whistleTakes(_ kind: AttachmentKind, fromPhotoPicker: Bool) -> Bool {
    guard state.isWhistle else { return true }
    return fromPhotoPicker
      ? kind == .image && state.offersPhotos : kind == .file && state.offersFiles
  }

  /// Adds `items` to the selection, each source once, up to `SendAttachmentsUseCase.maxItems`
  /// items in all; says so when some did not fit. Returns whether every item went in.
  ///
  /// A voice note goes alone: while one is recorded, or about to be, or held, a pick that
  /// lands late (a cloud file read slowly, a camera frame still being kept) is refused, the note
  /// kept, and the reason said.
  @discardableResult
  func addToSelection(_ items: [PendingAttachment]) -> Bool {
    if holdsVoice() {
      messageSource.send(.attachmentErrorVoiceAlone)
      return false
    }
    var known = Set(state.pendingAttachments.map { CodeUnitKey($0.sourceUri) })
    var fresh: [PendingAttachment] = []
    for item in items where known.insert(CodeUnitKey(item.sourceUri)).inserted {
      fresh.append(item)
    }
    let room = SendAttachmentsUseCase.maxItems - state.pendingAttachments.count
    let allAdded = fresh.count <= room
    state.pendingAttachments += fresh.prefix(max(room, 0))
    if !allAdded { messageSource.send(.attachmentErrorTooManyItems) }
    return allAdded
  }

  /// The chip's remove button: the item leaves the selection, its "send as file" with it, a camera
  /// frame leaves memory, a camera recording's file is deleted, and a pick's copy goes. "View once"
  /// goes off with the last item only.
  public func onRemoveAttachment(_ item: PendingAttachment) {
    state.pendingAttachments.removeAll { KotlinText.equals($0.sourceUri, item.sourceUri) }
    if state.pendingAttachments.isEmpty { state.viewOnce = false }
    if item.isKeptByApp {
      discardCaptured(item)
    } else {
      discardPicks([item.sourceUri])
    }
  }

  /// Hands `uris`, picks no selection holds, back to the staging, which deletes their copies
  /// (iOS's own: Android's picks are URIs their providers own).
  func discardPicks(_ uris: [String]) {
    for uri in uris { pickStaging?.discard(sourceUri: uri) }
  }

  /// Drops what the camera made for `item`: its frame from memory, or its recording from `tmp/`.
  func discardCaptured(_ item: PendingAttachment) {
    if item.kind == .video {
      discardCameraVideoUseCase(sourceUri: item.sourceUri)
    } else {
      discardCapturedPhotoUseCase(sourceUri: item.sourceUri)
    }
  }

  /// "Send as file" on `item`'s chip: that photo alone leaves as a file, as picked. Only a
  /// picked photo offers the choice (`PendingAttachment.offersSendAsFile`); any other item is left
  /// as it is, and so is every item in a whistle thread (`ChatUiState.offersSendAsFile`).
  public func onSendAsFileChanged(_ item: PendingAttachment, sendAsFile: Bool) {
    guard state.offersSendAsFile else { return }
    state.pendingAttachments = state.pendingAttachments.map { held in
      guard KotlinText.equals(held.sourceUri, item.sourceUri), held.offersSendAsFile else {
        return held
      }
      var changed = held
      changed.sendAsFile = sendAsFile
      return changed
    }
  }
}
