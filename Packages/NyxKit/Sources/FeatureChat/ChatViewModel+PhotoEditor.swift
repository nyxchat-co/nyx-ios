import CoreGraphics
import Foundation
import NyxDomain
import NyxFoundation

/// The pending photo the editor is open on, with the bitmap it works on.
public struct PhotoEditing: Identifiable {
  public let id = UUID()
  public let item: PendingAttachment
  public let image: CGImage
}

/// The photo editor (A13): a pending photo is opened, edited on screen, and comes back in the
/// strip in the place of the original.
extension ChatViewModel {
  /// The edit button of `item`'s chip: the photo is decoded for the editor, which then opens over
  /// the chat. One that cannot be read is said so.
  public func onEditAttachment(_ item: PendingAttachment) {
    guard let photoEditor, editing == nil, item.kind == .image, !item.sendAsFile else { return }
    launchWithErrorHandling { [self] in
      guard let image = await photoEditor.open(sourceUri: item.sourceUri) else {
        messageSource.send(.attachmentErrorPrepare)
        return
      }
      // The item may have been removed while it decoded, or the chat may be gone
      guard !isCleared, holds(item) else { return }
      editing = PhotoEditing(item: item, image: image)
    }
  }

  /// The editor was left without Done, or the app locked: the edits are dropped. A save under way
  /// finds the editor gone and gives its frame back.
  public func onEditorClosed() {
    editing = nil
    isSavingEdit = false
  }

  /// Done: the edited bitmap is written as a camera frame is, kept in memory, and takes the place
  /// of the original in the strip, which is given back. The editor stays up, saving, until the
  /// item is replaced, so Send cannot go out with the original.
  public func onEditorDone(_ edited: CGImage) {
    guard let photoEditor, let session = editing, !isSavingEdit else { return }
    isSavingEdit = true
    launchWithErrorHandling { [self] in
      defer {
        if editing?.id == session.id {
          editing = nil
          isSavingEdit = false
        }
      }
      guard let jpeg = await photoEditor.encode(edited) else {
        if editing?.id == session.id { messageSource.send(.attachmentErrorPrepare) }
        return
      }
      var params = CapturedPhotoParams(jpeg: jpeg, rotationDegrees: 0)
      guard let kept = try await keepCapturedPhotoUseCase(&params) else {
        if editing?.id == session.id { messageSource.send(.attachmentErrorPrepare) }
        return
      }
      // The editor was closed meanwhile (the app locked), or the original left the strip: the
      // frame must not outlive that
      guard editing?.id == session.id, !isCleared,
        let index = state.pendingAttachments.firstIndex(where: { held in
          KotlinText.equals(held.sourceUri, session.item.sourceUri)
        })
      else {
        discardCapturedPhotoUseCase(sourceUri: kept.sourceUri)
        return
      }
      state.pendingAttachments[index] = PendingAttachment(
        sourceUri: kept.sourceUri, kind: .image,
        origin: session.item.origin == .camera ? .camera : .edited,
        displayName: session.item.displayName)
      if session.item.isKeptByApp {
        discardCaptured(session.item)
      } else {
        discardPicks([session.item.sourceUri])
      }
    }
  }

  private func holds(_ item: PendingAttachment) -> Bool {
    state.pendingAttachments.contains { KotlinText.equals($0.sourceUri, item.sourceUri) }
  }
}
