import NyxDomain
import NyxProtocol
import Testing

@testable import FeatureChat

/// Which warnings Send waits on in a whistle thread (`docs/protocols/attachments.md`), and how a
/// document's name choice reaches the item the use case takes: nyx-android's
/// `WhistleConfirmationTest`, case for case.
struct WhistleConfirmationTests {
  private static let photo1 =
    "content://media/picker/0/com.android.providers.media.photopicker/media/1"
  private static let photo2 =
    "content://media/picker/0/com.android.providers.media.photopicker/media/2"
  private static let document1 = "content://com.android.providers.downloads.documents/document/42"
  private static let document2 = "content://com.android.providers.downloads.documents/document/43"

  @Test("should warn before the first photo only, once for several")
  func photoWarningOnce() {
    let photos = [Self.photo(Self.photo1), Self.photo(Self.photo2)]

    #expect(
      whistleConfirmationsFor(photos, hasSentImage: false) == [WhistleConfirmation(.photo)])
    #expect(whistleConfirmationsFor(photos, hasSentImage: true).isEmpty)
  }

  @Test("should show a sheet per document, after the photo warning, in selection order")
  func sheetPerDocument() {
    let items = [
      Self.document(Self.document1, "minutes.docx"), Self.photo(Self.photo1),
      Self.document(Self.document2, nil),
    ]

    #expect(
      whistleConfirmationsFor(items, hasSentImage: false) == [
        WhistleConfirmation(.photo),
        WhistleConfirmation(.document, sourceUri: Self.document1, displayName: "minutes.docx"),
        WhistleConfirmation(.document, sourceUri: Self.document2, displayName: nil),
      ])
    // A photo sent before leaves the documents' sheets
    #expect(
      whistleConfirmationsFor(items, hasSentImage: true).map(\.warning) == [.document, .document])
  }

  @Test("should start every document sheet with its name choice off")
  func nameChoiceStartsOff() {
    #expect(
      whistleConfirmationsFor([Self.document(Self.document1, "a.pdf")], hasSentImage: true)
        .allSatisfy { !$0.keepOriginalName })
  }

  @Test("should carry a document's kept name to the item it sends, and nothing else's")
  func keptNameReachesItem() {
    var kept = Self.document(Self.document1, "a.pdf")
    kept.keepOriginalName = true
    #expect(
      kept.toOutgoing()
        == OutgoingAttachment(sourceUri: Self.document1, kind: .file, keepOriginalName: true))
    #expect(
      Self.document(Self.document1, "a.pdf").toOutgoing()
        == OutgoingAttachment(sourceUri: Self.document1, kind: .file))
    // A photo, and an animated picture made a file, never carry it
    var photo = Self.photo(Self.photo1)
    photo.keepOriginalName = true
    #expect(!photo.toOutgoing().keepOriginalName)
    let animated = PendingAttachment(
      sourceUri: Self.photo1, kind: .file, origin: .photoPicker, keepOriginalName: true)
    #expect(
      animated.toOutgoing()
        == OutgoingAttachment(sourceUri: Self.photo1, kind: .file, sentAsFile: true))
  }

  @Test("should keep the document out of a confirmation's text")
  func documentOutOfText() {
    let confirmation = WhistleConfirmation(
      .document, sourceUri: Self.document1, displayName: "secret plans.pdf")

    for text in [String(describing: confirmation), String(reflecting: confirmation)] {
      #expect(!text.contains(Self.document1))
      #expect(!text.contains("secret"))
    }
  }

  private static func photo(_ uri: String) -> PendingAttachment {
    PendingAttachment(sourceUri: uri, kind: .image, origin: .photoPicker)
  }

  private static func document(_ uri: String, _ name: String?) -> PendingAttachment {
    PendingAttachment(sourceUri: uri, kind: .file, origin: .document, displayName: name)
  }
}
