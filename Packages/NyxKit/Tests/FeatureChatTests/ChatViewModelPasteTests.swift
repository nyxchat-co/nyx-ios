import Foundation
import NyxDomain
import NyxTestSupport
import Testing

@testable import FeatureChat

/// An image pasted into the field or inserted by a keyboard.
@MainActor
@Suite(.timeLimit(.minutes(1)))
struct ChatViewModelPasteTests {
  private let fixture = ChatFixture()

  /// A one-pixel PNG.
  static let png = PastedImage(
    data: Data(
      base64Encoded:
        "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNkYPhfDwAChwGA60e6kgAAAABJRU5ErkJggg=="
    )!)

  @Test("a pasted image is staged as a file of its own format and joins the selection as a photo")
  func pasteBecomesAPendingAttachment() async throws {
    let vm = await fixture.directViewModel()
    fixture.classifyPickedAttachments.stub(answer: { params in
      ClassifiedPicks(
        items: params.uris.map {
          ClassifiedPick(
            item: OutgoingAttachment(sourceUri: $0, kind: .image), displayName: nil, size: nil)
        },
        tooLarge: [])
    })

    vm.onImagePasted(Self.png)
    #expect(await settle(vm))

    let staged = try #require(fixture.pickStaging.documents.first?.first)
    #expect(staged.pathExtension == "png")
    #expect(vm.state.pendingAttachments.map(\.kind) == [.image])
    #expect(vm.state.pendingAttachments.first?.origin == .photoPicker)
  }

  @Test("edit mode takes no image")
  func editModeRefuses() async {
    let vm = await fixture.directViewModel()
    fixture.stubMessages([ChatFixture.didMessage(id: "own", senderId: ChatFixture.ownDid)])
    vm.state.editing = EditingMessage(messageId: "own", original: "x")

    vm.onImagePasted(Self.png)
    #expect(await settle(vm))

    #expect(fixture.pickStaging.documents.isEmpty)
    #expect(vm.state.pendingAttachments.isEmpty)
  }
}
