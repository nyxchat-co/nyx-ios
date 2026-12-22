import Foundation
import NyxDesignSystem
import NyxDomain
import NyxL10n
import NyxProtocol
import NyxTestSupport
import Testing

@testable import FeatureChat

/// The tests of `ChatViewModelTests` on picks (iOS-only); helpers.
extension ChatViewModelTests {
  // MARK: Picks (iOS-only)

  @Test(
    "a pick marks the picks as being read before its job starts, as Dispatchers.Main.immediate",
    arguments: [true, false])
  func pickMarksAddingBeforeLaunch(fromPhotoPicker: Bool) async {
    // Given
    let vm = await fixture.loadedViewModel()
    #expect(!vm.state.isAddingAttachments)

    // When
    if fromPhotoPicker {
      vm.onPhotosPicked(["content://media/picked/1"])
    } else {
      vm.onDocumentsPicked(["content://documents/picked/1"])
    }

    // Then: set in the call, while the job has not yet asked for the kinds
    #expect(vm.state.isAddingAttachments)
    #expect(fixture.classifyPickedAttachments.calls.isEmpty)
    #expect(await advanceUntilIdle(vm))
    #expect(fixture.classifyPickedAttachments.calls.map(\.fromPhotoPicker) == [fromPhotoPicker])
    #expect(!vm.state.isAddingAttachments)
  }

  @Test("a pick of blank texts alone marks nothing and starts no job")
  func blankPickMarksNothing() async {
    let vm = await fixture.loadedViewModel()

    vm.onPhotosPicked(["", " "])

    #expect(!vm.state.isAddingAttachments)
    #expect(await advanceUntilIdle(vm))
    #expect(fixture.classifyPickedAttachments.calls.isEmpty)
  }

  @Test(
    "picks still being staged keep the mic and the + busy from the picker's close until they arrive"
  )
  func stagingMarksAdding() async {
    // Given a chat that offers the mic
    let vm = await fixture.directViewModel()
    #expect(vm.state.showsVoiceRecorder)
    #expect(!vm.state.isAddingAttachments)

    // When the picker closes with picks still being staged
    vm.onPicksStaging()

    // Then the "+" is busy, the mic gives way to Send, and a press records nothing
    #expect(vm.state.isAddingAttachments)
    #expect(!vm.state.showsVoiceRecorder)
    vm.onVoiceRecordPressed()
    #expect(await settle(vm))
    #expect(fixture.startVoiceRecording.callCount == 0)
    #expect(!vm.state.isRecordingVoice)

    // When the staged picks arrive: read, held, and the composer free once they are in
    fixture.classifyEveryPickAsFile()
    vm.onDocumentsPicked([TestSources.document])
    #expect(vm.state.isAddingAttachments)
    #expect(await settle(vm))
    #expect(!vm.state.isAddingAttachments)
    #expect(vm.state.pendingAttachments.map(\.sourceUri) == [TestSources.document])
  }

  @Test(
    "staging that brings nothing frees the composer again", arguments: [[String](), ["", " "]])
  func emptyStagingFrees(uris: [String]) async {
    let vm = await fixture.directViewModel()
    vm.onPicksStaging()

    vm.onPhotosPicked(uris)

    #expect(!vm.state.isAddingAttachments)
    #expect(vm.state.showsVoiceRecorder)
    #expect(await settle(vm))
    #expect(fixture.classifyPickedAttachments.calls.isEmpty)
  }

  @Test("picks the selection does not take are handed back to the staging, so their copies go")
  func refusedPicksDiscarded() async {
    // Given a selection one short of full
    let vm = await fixture.directViewModel()
    fixture.classifyEveryPickAsFile()
    vm.onDocumentsPicked(
      ChatFixture.documents(SendAttachmentsUseCase.maxItems - 1, tag: "held"))
    #expect(await settle(vm))
    let (fits, large, long, past) = (
      TestSources.photo, TestSources.photo2, TestSources.animated, TestSources.document2
    )
    fixture.classifyPickedAttachments.stub(
      ClassifiedPicks(
        items: [Self.pick(fits, .image), Self.pick(past, .file)],
        tooLarge: [large], tooLong: [long]))

    // When a pick brings one that fits, one too large, one too long and one past the limit
    vm.onPhotosPicked([fits, large, long, past])
    #expect(await settle(vm))

    // Then only the one that fits is held, and every other copy goes
    #expect(vm.state.pendingAttachments.count == SendAttachmentsUseCase.maxItems)
    #expect(vm.state.pendingAttachments.last?.sourceUri == fits)
    #expect(fixture.pickStaging.discarded == [large, long, past])
  }

  @Test("picks that cannot be read, or that are being read as the chat goes, are handed back")
  func unreadPicksDiscarded() async {
    // When the kinds cannot be read
    let vm = await fixture.directViewModel()
    fixture.classifyPickedAttachments.stub(answer: { _ in throw TestFailure("unreadable") })
    vm.onDocumentsPicked([TestSources.document])
    #expect(await settle(vm))

    // Then the pick's copy goes
    #expect(fixture.pickStaging.discarded == [TestSources.document])
    #expect(vm.state.pendingAttachments.isEmpty)

    // When the chat goes while a pick is read
    let classified = TestGate()
    fixture.classifyPickedAttachments.stub(answer: { _ in
      try await classified.wait()
      return ClassifiedPicks(items: [], tooLarge: [])
    })
    vm.onPhotosPicked([TestSources.photo])
    #expect(await waitUntil { fixture.classifyPickedAttachments.calls.count == 2 })
    vm.clear()

    // Then its copy goes too
    #expect(
      await waitUntil {
        fixture.pickStaging.discarded == [TestSources.document, TestSources.photo]
      })
  }

  @Test(
    "picks that come once the chat is gone, or just before, are handed back without being read")
  func latePicksDiscarded() async {
    // When the chat goes before the picks' job runs
    let vm = await fixture.directViewModel()
    vm.onDocumentsPicked([TestSources.document])
    vm.clear()
    #expect(await settle(vm))

    // Then their copies go, once
    #expect(fixture.pickStaging.discarded == [TestSources.document])

    // When picks come once it went
    vm.onPhotosPicked([TestSources.photo, TestSources.photo2])

    // Then theirs go at once
    #expect(
      fixture.pickStaging.discarded == [
        TestSources.document, TestSources.photo, TestSources.photo2,
      ])
    #expect(fixture.classifyPickedAttachments.calls.isEmpty)
  }

  @Test("the selection's picks are handed back to the staging when the chat goes, its frame not")
  func selectionDiscardedOnLeave() async {
    // Given a camera photo, a document and a photo held
    let vm = await fixture.directViewModel()
    fixture.keepEveryFrame()
    fixture.classifyEveryPickAsFile()
    vm.onPhotoCaptured(jpeg: Data(count: 3), rotationDegrees: 0)
    #expect(await settle(vm))
    vm.onDocumentsPicked([TestSources.document])
    #expect(await settle(vm))
    vm.onPhotosPicked([TestSources.photo])
    #expect(await settle(vm))
    #expect(vm.state.pendingAttachments.count == 3)

    // When
    vm.clear()

    // Then each pick's copy goes, and the frame leaves memory through the camera's discard
    #expect(fixture.pickStaging.discarded == [TestSources.document, TestSources.photo])
    #expect(fixture.capturedPhotos.calls.contains(.discard(sourceUri: TestSources.capture)))
  }

  @Test(
    "a pick that went with a message is not handed back: the attachment layer deletes it once encrypted"
  )
  func sentPickKept() async {
    let vm = await fixture.directViewModel()
    fixture.classifyEveryPickAsFile()
    vm.onDocumentsPicked([TestSources.document])
    #expect(await settle(vm))

    vm.sendMessage()
    #expect(await settle(vm))
    vm.clear()

    #expect(fixture.sendAttachments.calls.count == 1)
    #expect(vm.state.pendingAttachments.isEmpty)
    #expect(fixture.pickStaging.discarded.isEmpty)
  }

  // MARK: Helpers

  nonisolated static func pick(_ uri: String, _ kind: AttachmentKind) -> ClassifiedPick {
    ClassifiedPick(
      item: OutgoingAttachment(sourceUri: uri, kind: kind), displayName: nil, size: nil)
  }

  func leaveCalled() -> Bool {
    fixture.groupRepository.calls.contains { if case .leaveGroup = $0 { true } else { false } }
  }

  func removeCalled() -> Bool {
    fixture.groupRepository.calls.contains { if case .removeMember = $0 { true } else { false } }
  }

  func deleteCalled() -> Bool {
    fixture.messageRepository.calls.contains {
      if case .deleteConversation = $0 { true } else { false }
    }
  }

  func resendCalled() -> Bool {
    fixture.messageRepository.calls.contains { if case .getMessage = $0 { true } else { false } }
  }
}
