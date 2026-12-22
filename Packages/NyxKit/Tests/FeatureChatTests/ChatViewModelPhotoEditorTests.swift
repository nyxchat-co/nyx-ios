import CoreGraphics
import Foundation
import NyxDomain
import NyxProtocol
import NyxTestSupport
import Testing
import os

@testable import FeatureChat

/// The photo editor's way through the composer (A13): a pending photo is opened, and what Done
/// hands back takes its place in the strip, as a frame kept in memory, with the original given
/// back.
@Suite("ChatViewModel photo editor")
@MainActor
struct ChatViewModelPhotoEditorTests {
  let fixture = ChatFixture()

  private nonisolated static func bitmap() -> CGImage {
    let context = CGContext(
      data: nil, width: 8, height: 8, bitsPerComponent: 8, bytesPerRow: 0,
      space: CGColorSpace(name: CGColorSpace.sRGB)!,
      bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
    return context.makeImage()!
  }

  /// A chat holding the picked photo `TestSources.photo` between two documents.
  private func chatHoldingPhoto() async throws -> (ChatViewModel, PendingAttachment) {
    let vm = await fixture.directViewModel()
    fixture.classifyPickedAttachments.stub(
      answer: { params in
        ClassifiedPicks(
          items: params.uris.map {
            ClassifiedPick(
              item: OutgoingAttachment(
                sourceUri: $0, kind: $0 == TestSources.photo ? .image : .file),
              displayName: nil, size: nil)
          }, tooLarge: [])
      })
    vm.onPhotosPicked([TestSources.photo])
    vm.onDocumentsPicked([TestSources.document])
    #expect(await settle(vm))
    let photo = try #require(vm.state.pendingAttachments.first { $0.kind == .image })
    return (vm, photo)
  }

  @Test(
    "should replace the picked photo with the edited one, in its place, and give the original back")
  func editedItemReplacesOriginal() async throws {
    // Given a held photo and an editor that opens it and writes what it is given
    let (vm, photo) = try await chatHoldingPhoto()
    let order = vm.state.pendingAttachments.map(\.sourceUri)
    fixture.photoEditor.stub {
      $0.open = { _ in Self.bitmap() }
      $0.encode = { _ in Data([0xFF, 0xD8, 0xFF]) }
    }
    fixture.capturedPhotos.stub { $0.keep = { _, _ in TestSources.capture } }

    // When it is edited and Done is pressed
    vm.onEditAttachment(photo)
    #expect(await settle(vm))
    #expect(vm.editing?.item == photo)
    vm.onEditorDone(Self.bitmap())
    #expect(await settle(vm))

    // Then the frame took the photo's place, the editor closed, and the pick's copy went
    #expect(vm.editing == nil)
    #expect(
      fixture.photoEditor.calls == [
        .open(sourceUri: TestSources.photo), .encode(width: 8, height: 8),
      ])
    #expect(fixture.capturedPhotos.calls == [.keep(jpegBytes: 3, rotationDegrees: 0)])
    let after = vm.state.pendingAttachments
    #expect(
      after.map(\.sourceUri) == order.map { $0 == TestSources.photo ? TestSources.capture : $0 })
    #expect(after.first { $0.sourceUri == TestSources.capture }?.origin == .edited)
    #expect(fixture.pickStaging.discarded == [TestSources.photo])
  }

  /// Holds `encode` until a test lets it go.
  private final class Gate: Sendable {
    private let continuation = OSAllocatedUnfairLock<CheckedContinuation<Void, Never>?>(
      initialState: nil)
    private let opened = OSAllocatedUnfairLock(initialState: false)

    func wait() async {
      await withCheckedContinuation { next in
        if opened.withLock({ $0 }) { next.resume() } else { continuation.withLock { $0 = next } }
      }
    }

    func open() {
      opened.withLock { $0 = true }
      continuation.withLock { $0 }?.resume()
    }
  }

  @Test("should keep the editor up, saving, until the edited photo has replaced the original")
  func editorStaysUpWhileSaving() async throws {
    let (vm, photo) = try await chatHoldingPhoto()
    let gate = Gate()
    fixture.photoEditor.stub {
      $0.open = { _ in Self.bitmap() }
      $0.encode = { _ in
        await gate.wait()
        return Data([0xFF, 0xD8, 0xFF])
      }
    }
    fixture.capturedPhotos.stub { $0.keep = { _, _ in TestSources.capture } }
    vm.onEditAttachment(photo)
    #expect(await settle(vm))

    vm.onEditorDone(Self.bitmap())

    // Still the original in the strip, and the editor still covers the chat
    #expect(vm.isSavingEdit)
    #expect(vm.editing != nil)
    #expect(vm.state.pendingAttachments.contains(photo))
    gate.open()
    #expect(await settle(vm))
    #expect(!vm.isSavingEdit)
    #expect(vm.editing == nil)
    #expect(!vm.state.pendingAttachments.contains(photo))
  }

  @Test("should give the frame back when the editor closes, as the lock does, during the save")
  func lockDuringSave() async throws {
    let (vm, photo) = try await chatHoldingPhoto()
    let gate = Gate()
    fixture.photoEditor.stub {
      $0.open = { _ in Self.bitmap() }
      $0.encode = { _ in
        await gate.wait()
        return Data([0xFF, 0xD8, 0xFF])
      }
    }
    fixture.capturedPhotos.stub { $0.keep = { _, _ in TestSources.capture } }
    vm.onEditAttachment(photo)
    #expect(await settle(vm))
    vm.onEditorDone(Self.bitmap())

    vm.onEditorClosed()
    gate.open()
    #expect(await settle(vm))

    #expect(fixture.capturedPhotos.calls.contains(.discard(sourceUri: TestSources.capture)))
    #expect(vm.state.pendingAttachments.contains(photo))
    #expect(!vm.state.pendingAttachments.contains { $0.sourceUri == TestSources.capture })
  }

  @Test("should keep the original when the editor is left without Done")
  func leavingKeepsOriginal() async throws {
    let (vm, photo) = try await chatHoldingPhoto()
    fixture.photoEditor.stub { $0.open = { _ in Self.bitmap() } }
    let before = vm.state.pendingAttachments

    vm.onEditAttachment(photo)
    #expect(await settle(vm))
    vm.onEditorClosed()

    #expect(vm.editing == nil)
    #expect(vm.state.pendingAttachments == before)
    #expect(fixture.pickStaging.discarded.isEmpty)
  }

  @Test("should say so, and keep the original, when the photo cannot be opened")
  func unreadablePhoto() async throws {
    let (vm, photo) = try await chatHoldingPhoto()
    let toasts = StreamLog(vm.transientMessages)

    vm.onEditAttachment(photo)
    #expect(await settle(vm))

    #expect(await toasts.waitFor(count: 1))
    #expect(toasts.elements == [.attachmentErrorPrepare])
    #expect(vm.editing == nil)
    #expect(vm.state.pendingAttachments.contains(photo))
  }

  @Test("should not edit a document, or a photo that goes as a file")
  func notEditable() async throws {
    let (vm, photo) = try await chatHoldingPhoto()
    fixture.photoEditor.stub { $0.open = { _ in Self.bitmap() } }
    let document = try #require(vm.state.pendingAttachments.first { $0.kind == .file })
    var asFile = photo
    asFile.sendAsFile = true

    vm.onEditAttachment(document)
    vm.onEditAttachment(asFile)
    #expect(await settle(vm))

    #expect(vm.editing == nil)
    #expect(fixture.photoEditor.calls.isEmpty)
  }
}
