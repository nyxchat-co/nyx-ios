import AVFoundation
import Foundation
import NyxDesignSystem
import NyxDomain
import NyxFoundation
import NyxL10n
import NyxProtocol
import Observation

/// The attach control, its sheet and the pickers.
extension ChatViewModel {
  /// Follows whether this chat's last send was refused for want of a payment token.
  func followPaymentNotice() {
    guard paymentNoticeJob == nil, let observePaymentNotices else { return }
    let id = conversationId
    paymentNoticeJob = launchWithErrorHandling { [self] in
      for await chats in observePaymentNotices() {
        try Task.checkCancellation()
        state.needsSubscription = chats.contains(id)
      }
    }
  }

  /// Follows a whistle thread's record, so the attach control and the mic appear, change and
  /// go as a later `features` from the thread DID replaces it. Nothing is read for any other
  /// conversation, nor before the row says which it is.
  func followWhistleAttachmentSupport() {
    guard hasAppeared, !conversationId.isEmpty, !whistleSupportFailed else { return }
    let isWhistle = state.isWhistle
    if followedIsWhistle == isWhistle { return }
    followedIsWhistle = isWhistle
    whistleSupportJob?.cancel()
    guard isWhistle else {
      state.whistleAttachmentSupport = nil
      return
    }
    whistleSupportJob = launchWithErrorHandling { [self] in
      do {
        for try await support in observeWhistleAttachmentSupportUseCase(
          conversationId: conversationId)
        {
          try Task.checkCancellation()
          state.whistleAttachmentSupport = support
          deliverSharedInIfReady()
        }
      } catch is CancellationError {
        throw CancellationError()
      } catch {
        // The type only
        log.warning("Whistle features stream failed: \(errorTypeName(error))")
        whistleSupportFailed = true
        state.whistleAttachmentSupport = nil
      }
    }
  }

  /// A whistle thread on screen holds its link open for as long as it is there, and shows why a
  /// message waits while Tor is not ready (`WhistleTransport`), and once the wait has gone on for
  /// `AppConstants.Whistle.torStalledAfter`, that it has stalled. A thread that is no whistle
  /// starts nothing, nor before the row says which it is.
  func followWhistleLink() {
    guard hasAppeared, !conversationId.isEmpty else { return }
    let isWhistle = state.isWhistle
    if followedLinkIsWhistle == isWhistle { return }
    followedLinkIsWhistle = isWhistle
    whistleLinkJob?.cancel()
    whistleBusyJob?.cancel()
    guard isWhistle else {
      state.isWhistleWaitingForTor = false
      state.isWhistleTorStalled = false
      state.whistleBusyRetryAt = nil
      return
    }
    let busy = observeWhistleBusy(conversationId)
    whistleBusyJob = launchWithErrorHandling { [self] in
      for await retryAt in busy {
        try Task.checkCancellation()
        state.whistleBusyRetryAt = retryAt
      }
    }
    let transport = whistleTransport
    let conversationId = conversationId
    whistleLinkJob = launchWithErrorHandling { [self] in
      transport.pin(conversationId)
      defer {
        transport.unpin(conversationId)
        torStallJob?.cancel()
      }
      for await link in transport.state(of: conversationId) {
        try Task.checkCancellation()
        torStallJob?.cancel()
        if case .waitingForTor(let since) = link {
          state.isWhistleWaitingForTor = true
          watchTorStall(since: since)
        } else {
          state.isWhistleWaitingForTor = false
          state.isWhistleTorStalled = false
        }
      }
    }
  }

  /// Sets `isWhistleTorStalled` once the wait that began at `since` has lasted as long as it takes.
  /// The link stamps `since` on the monotonic clock, so the time already waited is read from it; the
  /// rest is slept on `clock`.
  private func watchTorStall(since: ContinuousClock.Instant) {
    let remaining = AppConstants.Whistle.torStalledAfter - since.duration(to: .now)
    state.isWhistleTorStalled = remaining <= .zero
    guard remaining > .zero else { return }
    torStallJob = launchWithErrorHandling { [self] in
      try await clock.sleep(for: remaining)
      state.isWhistleTorStalled = true
    }
  }

  /// The attach control was tapped. Available: the sheet opens, and a group's members who have not
  /// been sent our features get them.
  public func onAttachClicked() {
    guard state.canSendMessage else { return }
    // A voice note goes alone: it is sent or removed before anything is picked
    if state.pendingVoiceNote != nil {
      messageSource.send(.attachmentErrorVoiceAlone)
      return
    }
    switch state.attachAvailability {
    case .available:
      state.showAttachSheet = true
    case .hidden:
      break
    }
  }

  public func onAttachSheetDismissed() {
    state.showAttachSheet = false
  }

  /// "Camera" on the sheet: the sheet gives way to the in-app camera.
  public func onCameraRequested() {
    state.showAttachSheet = false
    state.showCamera = true
  }

  public func onCameraClosed() {
    state.showCamera = false
  }

  /// The camera took a photo: the frame is kept in memory, upright, and joins the selection as a
  /// photo. A frame that cannot be read is said so; one that would pass the
  /// item limit is dropped again.
  public func onPhotoCaptured(jpeg: Data, rotationDegrees: Int) {
    state.showCamera = false
    launchWithErrorHandling { [self] in
      var params = CapturedPhotoParams(jpeg: jpeg, rotationDegrees: rotationDegrees)
      guard let kept = try await keepCapturedPhotoUseCase(&params) else {
        messageSource.send(.attachmentErrorCaptureFailed)
        return
      }
      let added = addToSelection([
        PendingAttachment(sourceUri: kept.sourceUri, kind: kept.kind, origin: .camera)
      ])
      if !added { discardCapturedPhotoUseCase(sourceUri: kept.sourceUri) }
    }
  }

  /// The camera's video mode starts a recording: a fresh file under `tmp/` for it (the attachments
  /// protocol, "Camera video"), or nil when none can be made, and the camera says it could not
  /// record.
  public func newCameraVideo() async throws -> CameraVideoTarget? {
    do {
      return try await startCameraVideoUseCase()
    } catch is CancellationError {
      throw CancellationError()
    } catch {
      // The type only: a message can name the path
      log.warning("Camera video not started: \(errorTypeName(error))")
      return nil
    }
  }

  /// The camera finished a recording: the camera gives way and the video joins the selection as a
  /// camera video, transcoded when the message goes. A recording that is gone or empty
  /// is said so; one where no peer takes videos any more, or that would pass the item limit, is
  /// deleted again.
  public func onCameraVideoRecorded(sourceUri: String) {
    state.showCamera = false
    launchWithErrorHandling { [self] in
      guard let kept = try await keepCameraVideoUseCase(sourceUri) else {
        messageSource.send(.attachmentErrorRecordFailed)
        return
      }
      guard state.offersVideo else {
        discardCameraVideoUseCase(sourceUri: sourceUri)
        messageSource.send(.attachmentErrorNotAvailable)
        return
      }
      let added = addToSelection([
        PendingAttachment(
          sourceUri: kept.item.sourceUri, kind: kept.item.kind, origin: .camera, size: kept.size)
      ])
      if !added { discardCameraVideoUseCase(sourceUri: sourceUri) }
    }
  }

  /// The camera dropped a recording, failed or abandoned: its file goes.
  public func onCameraVideoDiscarded(sourceUri: String) {
    discardCameraVideoUseCase(sourceUri: sourceUri)
  }

  /// A picker closed with picks that are still being staged (iOS's own: Android's pickers hand
  /// their URIs back at once, and a photo still in iCloud or a long video can take a while to
  /// stage here). From the call on, Send stands where the mic does and the "+" is busy, as while
  /// picks are read, until `onPhotosPicked(_:)` or `onDocumentsPicked(_:)` brings them.
  public func onPicksStaging() {
    state.isAddingAttachments = true
  }

  /// An animated GIF or WebP the keyboard or the pasteboard handed over: kept as a copy of its own
  /// and added like a photo, so it goes as an animated image when its bytes are one.
  public func onAnimatedImagePasted(_ data: Data, pathExtension: String) {
    guard let pickStaging else { return }
    state.isAddingAttachments = true
    launchWithErrorHandling { [self] in
      guard let uri = await pickStaging.stagePasted(data, pathExtension: pathExtension) else {
        state.isAddingAttachments = false
        messageSource.send(.attachmentErrorNotAvailable)
        return
      }
      addPicked([uri], fromPhotoPicker: true)
    }
  }

  /// What the photo picker returned: photos and videos, an animated one going as an animated
  /// image up to the image cap, and as a file above it.
  public func onPhotosPicked(_ uris: [String]) { addPicked(uris, fromPhotoPicker: true) }

  /// What the document picker returned: files, whatever they hold.
  public func onDocumentsPicked(_ uris: [String]) { addPicked(uris, fromPhotoPicker: false) }

  /// An image was pasted into the field, or a keyboard inserted one: it joins the selection as a
  /// picked photo does. Ignored in edit mode and where the attach control is not available.
  public func onImagePasted(_ pasted: PastedImage) {
    guard let pickStaging, !state.isEditing, state.attachAvailability == .available else {
      return
    }
    launchWithErrorHandling { [self] in
      let folder = FileManager.default.temporaryDirectory
        .appendingPathComponent(UUID().uuidString, isDirectory: true)
      defer { try? FileManager.default.removeItem(at: folder) }
      try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
      let url = folder.appendingPathComponent("image").appendingPathExtension(pasted.fileExtension)
      try pasted.data.write(to: url, options: .completeFileProtection)
      addPicked(await pickStaging.stageDocuments([url]), fromPhotoPicker: true)
    }
  }
}
