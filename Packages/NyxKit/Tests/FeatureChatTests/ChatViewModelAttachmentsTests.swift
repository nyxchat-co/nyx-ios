import Foundation
import NyxDomain
import NyxFoundation
import NyxL10n
import NyxProtocol
import NyxTestSupport
import Testing

@testable import FeatureChat

/// The attach control's gating, the sheet's decisions, the camera's frames and videos, and sending
/// the selection (`docs/protocols/attachments.md`, "Capabilities: `features`" step 1).
/// nyx-android's `ChatViewModelAttachmentsTest`, case for case.
///
/// The view model's jobs settle as Android's `advanceUntilIdle()` lets them. Android's `toastsOf` is a `StreamLog` of the
/// transient messages, and `ViewModelStore.clear()` is `clear()`. The cases marked iOS-only check
/// the public handlers Android's suite leaves out.
@MainActor
@Suite(.timeLimit(.minutes(1)))
struct ChatViewModelAttachmentsTests {
  nonisolated static let anaGroupDid = "did:peer:2.Ez6LSpAnaInGroup"

  let fixture = ChatFixture()

  // MARK: Gating

  @Test(
    "should offer the mic and the attach control in a direct chat and a group, whatever the peers have announced"
  )
  func offeredWhateverThePeersAnnounced() async {
    let direct = await fixture.directViewModel()
    #expect(direct.state.attachAvailability == .available)
    #expect(direct.state.showsVoiceRecorder)

    stubGroupOfThree()
    let group = await fixture.loadedViewModel()
    #expect(group.state.attachAvailability == .available)
    #expect(group.state.showsVoiceRecorder)
  }

  @Test("should hide the control in a whistle thread")
  func hiddenInWhistle() async {
    var whistle = ChatFixture.didConversation()
    whistle.type = .whistle
    whistle.name = "Nyx Demo Desk"
    fixture.stubConversation(whistle)

    let vm = await fixture.loadedViewModel()

    #expect(vm.state.attachAvailability == .hidden)
  }

  @Test("should open the sheet and announce our features to the group when the control is tapped")
  func opensSheetAndAnnounces() async {
    // Given
    let vm = await fixture.directViewModel()

    // When
    vm.onAttachClicked()

    // Then
    #expect(vm.state.showAttachSheet)
  }

  // MARK: The sheet's decisions

  @Test(
    "should hold a still photo as an image and an animated one as a file, each with its name and size"
  )
  func stillAndAnimatedPhotos() async {
    // Given the classifier, reading the picks' bytes, decided for each
    let vm = await fixture.directViewModel()
    fixture.classifyPickedAttachments.stub(
      ClassifiedPicks(
        items: [
          ClassifiedPick(
            item: OutgoingAttachment(sourceUri: TestSources.photo, kind: .image),
            displayName: "IMG_0001.jpg", size: 1_200_000),
          ClassifiedPick(
            item: OutgoingAttachment(
              sourceUri: TestSources.animated, kind: .file, sentAsFile: true),
            displayName: "dance.gif", size: 300_000),
        ],
        tooLarge: []))

    // When
    vm.onPhotosPicked([TestSources.photo, TestSources.animated])
    #expect(await settle(vm))

    // Then
    let params = fixture.classifyPickedAttachments.calls
    #expect(params.map(\.uris) == [[TestSources.photo, TestSources.animated]])
    #expect(params.first?.fromPhotoPicker == true)
    #expect(
      vm.state.pendingAttachments == [
        PendingAttachment(
          sourceUri: TestSources.photo, kind: .image, origin: .photoPicker,
          displayName: "IMG_0001.jpg", size: 1_200_000),
        PendingAttachment(
          sourceUri: TestSources.animated, kind: .file, origin: .photoPicker,
          displayName: "dance.gif", size: 300_000),
      ])
    #expect(!vm.state.isAddingAttachments)
  }

  @Test("should hold documents as files")
  func documentsAsFiles() async {
    let vm = await fixture.directViewModel()
    fixture.classifyPickedAttachments.stub(
      ClassifiedPicks(items: [Self.pick(TestSources.document, .file)], tooLarge: []))

    vm.onDocumentsPicked([TestSources.document])
    #expect(await settle(vm))

    #expect(fixture.classifyPickedAttachments.calls.first?.fromPhotoPicker == false)
    #expect(
      vm.state.pendingAttachments == [
        PendingAttachment(sourceUri: TestSources.document, kind: .file, origin: .document)
      ])
  }

  @Test("should say a pick is too large and keep the rest")
  func tooLarge() async {
    let vm = await fixture.directViewModel()
    let toasts = StreamLog(vm.transientMessages)
    let huge = "\(TestSources.document)/huge"
    fixture.classifyPickedAttachments.stub(
      ClassifiedPicks(items: [Self.pick(TestSources.document, .file)], tooLarge: [huge]))

    vm.onDocumentsPicked([TestSources.document, huge])
    #expect(await settle(vm))

    #expect(await toasts.waitFor(count: 1))
    #expect(toasts.elements == [.attachmentErrorTooLarge])
    #expect(vm.state.pendingAttachments.count == 1)
  }

  @Test("should hold at most ten items and say so")
  func atMostTen() async {
    let vm = await fixture.directViewModel()
    let toasts = StreamLog(vm.transientMessages)
    fixture.classifyEveryPickAsFile()

    vm.onDocumentsPicked(ChatFixture.documents(8))
    #expect(await settle(vm))
    vm.onDocumentsPicked(ChatFixture.documents(3, tag: "more-"))
    #expect(await settle(vm))

    #expect(vm.state.pendingAttachments.count == SendAttachmentsUseCase.maxItems)
    #expect(await toasts.waitFor(count: 1))
    #expect(toasts.elements == [.attachmentErrorTooManyItems])
  }

  @Test("should hold each source once")
  func eachSourceOnce() async {
    let vm = await fixture.directViewModel()
    fixture.classifyPickedAttachments.stub(
      ClassifiedPicks(items: [Self.pick(TestSources.document, .file)], tooLarge: []))

    vm.onDocumentsPicked([TestSources.document])
    #expect(await settle(vm))
    vm.onDocumentsPicked([TestSources.document])
    #expect(await settle(vm))

    #expect(vm.state.pendingAttachments.count == 1)
  }

  // MARK: The camera frame

  @Test("should keep a captured frame in memory and hold it as a camera photo")
  func keepsCapturedFrame() async {
    // Given
    let vm = await fixture.directViewModel()
    vm.onAttachClicked()
    vm.onCameraRequested()
    #expect(!vm.state.showAttachSheet)
    #expect(vm.state.showCamera)
    let jpeg = Data([0xFF, 0xD8, 0xFF])
    // The keeper answers only for these bytes, so the frame it was handed is the one captured
    fixture.capturedPhotos.stub {
      $0.keep = { frame, _ in frame == Data([0xFF, 0xD8, 0xFF]) ? TestSources.capture : nil }
    }

    // When
    vm.onPhotoCaptured(jpeg: jpeg, rotationDegrees: 90)
    #expect(await settle(vm))

    // Then the frame and its turn went to the keeper, the camera closed, the photo is held
    #expect(fixture.capturedPhotos.calls == [.keep(jpegBytes: 3, rotationDegrees: 90)])
    #expect(!vm.state.showCamera)
    #expect(
      vm.state.pendingAttachments == [
        PendingAttachment(sourceUri: TestSources.capture, kind: .image, origin: .camera)
      ])
  }

  @Test("should say so when the frame cannot be kept")
  func frameNotKept() async {
    let vm = await fixture.directViewModel()
    let toasts = StreamLog(vm.transientMessages)

    vm.onPhotoCaptured(jpeg: Data(count: 3), rotationDegrees: 0)
    #expect(await settle(vm))

    #expect(await toasts.waitFor(count: 1))
    #expect(toasts.elements == [.attachmentErrorCaptureFailed])
    #expect(vm.state.pendingAttachments.isEmpty)
  }

  @Test("should drop a kept frame when its chip is removed, and keep a pick's grant alone")
  func dropsKeptFrameOnRemoval() async throws {
    // Given a camera photo and a document held
    let vm = await fixture.directViewModel()
    fixture.keepEveryFrame()
    fixture.classifyPickedAttachments.stub(
      ClassifiedPicks(items: [Self.pick(TestSources.document, .file)], tooLarge: []))
    vm.onPhotoCaptured(jpeg: Data(count: 3), rotationDegrees: 0)
    vm.onDocumentsPicked([TestSources.document])
    #expect(await settle(vm))
    let pending = vm.state.pendingAttachments
    let camera = try #require(pending.first { $0.origin == .camera })
    let document = try #require(pending.first { $0.origin == .document })

    // When
    vm.onRemoveAttachment(document)
    vm.onRemoveAttachment(camera)

    // Then the frame leaves memory; a pick had no grant taken yet, so nothing to give back
    #expect(vm.state.pendingAttachments.isEmpty)
    #expect(fixture.capturedPhotos.calls.contains(.discard(sourceUri: TestSources.capture)))
    #expect(!fixture.capturedPhotos.calls.contains(.discard(sourceUri: TestSources.document)))
    // iOS's own: the pick's staged copy goes, and the frame is not the staging's
    #expect(fixture.pickStaging.discarded == [TestSources.document])
  }

  @Test("should drop a kept frame that would pass the item limit")
  func dropsFramePastLimit() async {
    let vm = await fixture.directViewModel()
    fixture.classifyEveryPickAsFile()
    vm.onDocumentsPicked(ChatFixture.documents(SendAttachmentsUseCase.maxItems))
    #expect(await settle(vm))
    fixture.keepEveryFrame()

    vm.onPhotoCaptured(jpeg: Data(count: 3), rotationDegrees: 0)
    #expect(await settle(vm))

    #expect(fixture.capturedPhotos.calls.contains(.discard(sourceUri: TestSources.capture)))
    #expect(vm.state.pendingAttachments.count == SendAttachmentsUseCase.maxItems)
  }

  // MARK: Videos

  @Test("should offer videos in a direct chat")
  func videosInDirectChat() async {
    #expect(await fixture.directViewModel().state.offersVideo)
  }

  @Test("should hold a picked video as a video, with its name and size")
  func pickedVideo() async {
    let vm = await fixture.directViewModel()
    fixture.classifyPickedAttachments.stub(
      ClassifiedPicks(
        items: [
          ClassifiedPick(
            item: OutgoingAttachment(sourceUri: TestSources.video, kind: .video),
            displayName: "PXL_1.mp4", size: 61_700_000)
        ],
        tooLarge: []))

    vm.onPhotosPicked([TestSources.video])
    #expect(await settle(vm))

    #expect(
      vm.state.pendingAttachments == [
        PendingAttachment(
          sourceUri: TestSources.video, kind: .video, origin: .photoPicker,
          displayName: "PXL_1.mp4", size: 61_700_000)
      ])
  }

  @Test("should say a picked video is too long and keep the rest")
  func videoTooLong() async {
    let vm = await fixture.directViewModel()
    let toasts = StreamLog(vm.transientMessages)
    fixture.classifyPickedAttachments.stub(
      ClassifiedPicks(
        items: [Self.pick(TestSources.photo, .image)], tooLarge: [], tooLong: [TestSources.video]))

    vm.onPhotosPicked([TestSources.video, TestSources.photo])
    #expect(await settle(vm))

    #expect(await toasts.waitFor(count: 1))
    #expect(toasts.elements == [.attachmentErrorTooLong])
    #expect(vm.state.pendingAttachments.map(\.sourceUri) == [TestSources.photo])
  }

  @Test("should hand the camera a fresh recording target, or none when it cannot be made")
  func freshRecordingTarget() async throws {
    let vm = await fixture.directViewModel()
    fixture.startCameraVideo.stub(
      CameraVideoTarget(sourceUri: TestSources.recording, filePath: "/data/no_backup/tmp/1.mp4"))
    let target = try await vm.newCameraVideo()
    #expect(target?.sourceUri == TestSources.recording)
    #expect(target?.filePath == "/data/no_backup/tmp/1.mp4")

    fixture.startCameraVideo.stub(throwing: TestFailure("disk full"))
    #expect(try await vm.newCameraVideo() == nil)
  }

  @Test("should hold a finished recording as a camera video and close the camera")
  func holdsFinishedRecording() async {
    // Given
    let vm = await fixture.directViewModel()
    vm.onCameraRequested()
    fixture.keepCameraVideo.stub(answer: { uri in
      uri == TestSources.recording
        ? KeptCameraVideo(
          item: OutgoingAttachment(sourceUri: TestSources.recording, kind: .video), size: 9_000)
        : nil
    })

    // When
    vm.onCameraVideoRecorded(sourceUri: TestSources.recording)
    #expect(await settle(vm))

    // Then
    #expect(!vm.state.showCamera)
    #expect(
      vm.state.pendingAttachments == [
        PendingAttachment(
          sourceUri: TestSources.recording, kind: .video, origin: .camera, size: 9_000)
      ])
    #expect(fixture.cameraVideos.calls.isEmpty)
  }

  @Test("should say so when a recording is gone or empty")
  func recordingGone() async {
    let vm = await fixture.directViewModel()
    let toasts = StreamLog(vm.transientMessages)
    fixture.keepCameraVideo.stub(nil)

    vm.onCameraVideoRecorded(sourceUri: TestSources.recording)
    #expect(await settle(vm))

    #expect(await toasts.waitFor(count: 1))
    #expect(toasts.elements == [.attachmentErrorRecordFailed])
    #expect(vm.state.pendingAttachments.isEmpty)
  }

  @Test("should delete a recording that would pass the item limit")
  func deletesRecordingPastLimit() async {
    // Given ten items held
    let vm = await fixture.directViewModel()
    fixture.classifyEveryPickAsFile()
    vm.onDocumentsPicked(ChatFixture.documents(SendAttachmentsUseCase.maxItems))
    #expect(await settle(vm))
    fixture.keepCameraVideo.stub(answer: { uri in
      KeptCameraVideo(item: OutgoingAttachment(sourceUri: uri, kind: .video), size: 10)
    })

    // When
    vm.onCameraVideoRecorded(sourceUri: TestSources.recording)
    #expect(await settle(vm))

    // Then
    #expect(fixture.cameraVideos.calls.contains(.discard(sourceUri: TestSources.recording)))
    #expect(vm.state.pendingAttachments.count == SendAttachmentsUseCase.maxItems)
  }

  @Test(
    "should delete a recording when its chip is removed, the camera drops it or the screen goes")
  func deletesRecordingOnRemovalDropOrLeave() async throws {
    // Given a camera video and a camera photo held
    let vm = await fixture.directViewModel()
    let second = "\(TestSources.recording)-2"
    fixture.keepCameraVideo.stub(answer: { uri in
      uri == TestSources.recording || uri == "\(TestSources.recording)-2"
        ? KeptCameraVideo(item: OutgoingAttachment(sourceUri: uri, kind: .video), size: 9_000)
        : nil
    })
    fixture.keepEveryFrame()
    vm.onCameraVideoRecorded(sourceUri: TestSources.recording)
    vm.onPhotoCaptured(jpeg: Data(count: 3), rotationDegrees: 0)
    vm.onCameraVideoRecorded(sourceUri: second)
    #expect(await settle(vm))

    // When the first chip removed: the recording's file goes, by the video use case only
    let first = try #require(
      vm.state.pendingAttachments.first { $0.sourceUri == TestSources.recording })
    vm.onRemoveAttachment(first)
    #expect(fixture.cameraVideos.calls.contains(.discard(sourceUri: TestSources.recording)))
    #expect(!fixture.capturedPhotos.calls.contains(.discard(sourceUri: TestSources.recording)))

    // ...the camera drops a failed one
    vm.onCameraVideoDiscarded(sourceUri: "\(TestSources.recording)-3")
    #expect(
      fixture.cameraVideos.calls.contains(.discard(sourceUri: "\(TestSources.recording)-3")))

    // ...and the screen goes: each held capture by its own kind
    vm.clear()
    #expect(fixture.cameraVideos.calls.contains(.discard(sourceUri: second)))
    #expect(fixture.capturedPhotos.calls.contains(.discard(sourceUri: TestSources.capture)))
    #expect(!fixture.cameraVideos.calls.contains(.discard(sourceUri: TestSources.capture)))
  }

  @Test("should send a held video as a video")
  func sendsHeldVideo() async {
    let vm = await fixture.directViewModel()
    await fixture.hold(
      vm, OutgoingAttachment(sourceUri: TestSources.video, kind: .video), fromPhotoPicker: true)

    vm.sendMessage()
    #expect(await settle(vm))

    #expect(
      fixture.sendAttachments.calls.map(\.items) == [
        [OutgoingAttachment(sourceUri: TestSources.video, kind: .video)]
      ])
  }
}
