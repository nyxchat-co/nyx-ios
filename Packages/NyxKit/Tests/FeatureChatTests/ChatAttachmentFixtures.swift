import Foundation
import NyxDomain
import NyxProtocol
import NyxTestSupport
import PhotosUI
import Testing

@testable import FeatureChat

// What the attachment, voice note and whistle cases of `ChatViewModel` share: nyx-android's
// `ChatViewModelAttachmentsTest`, `ChatViewModelVoiceNotesTest` and
// `ChatViewModelWhistleAttachmentsTest` each keep their own copy of these fixtures.

/// Runs `viewModel`'s jobs until only the `open` streams it follows are left: `advanceUntilIdle()`
/// for a test whose fakes keep a stream open, as Android's `MutableStateFlow`s do.
///
/// - Returns: false when the jobs did not settle in time.
@MainActor
func settle(_ viewModel: ChatViewModel, open: Int = 0) async -> Bool {
  await waitUntil { viewModel.runningJobCount <= open }
}

/// An `AttachmentPickStaging` that records what it is handed: it names each staged copy after the
/// path of the file the document picker made, stages no photo, and records every copy the view
/// model hands back, in order.
@MainActor
final class RecordingPickStaging: AttachmentPickStaging {
  private(set) var documents: [[URL]] = []
  private(set) var discarded: [String] = []
  private(set) var pasted: [Data] = []

  func stagePhotos(_ results: [PHPickerResult]) async -> [String] { [] }

  func stageDocuments(_ urls: [URL]) async -> [String] {
    documents.append(urls)
    return urls.map { "staged:\($0.path)" }
  }

  func stagePasted(_ data: Data, pathExtension: String) async -> String? {
    pasted.append(data)
    return "staged:pasted"
  }

  func discard(sourceUri: String) {
    discarded.append(sourceUri)
  }
}

/// The sources the cases pick, capture and record, as nyx-android's tests name them.
enum TestSources {
  static let photo =
    "content://media/picker/0/com.android.providers.media.photopicker/media/1000012345"
  static let photo2 =
    "content://media/picker/0/com.android.providers.media.photopicker/media/1000012347"
  static let animated =
    "content://media/picker/0/com.android.providers.media.photopicker/media/1000012346"
  static let document = "content://com.android.providers.downloads.documents/document/42"
  static let document2 = "content://com.android.providers.downloads.documents/document/43"
  static let capture = "nyx-capture://0f8fad5b-d9cb-469f-a165-70867728950e"
  static let video =
    "content://media/picker/0/com.android.providers.media.photopicker/media/1000054321"
  static let recording =
    "file:///data/user/0/com.nyx.nyxchat/no_backup/tmp/7c9e6679-7425-40de-944b-e07fc1f90ae7.mp4"
}

extension ChatFixture {
  /// A whistle thread that receives every kind, up to 100 MiB.
  nonisolated static let receivesAll = receives(.image, .video, .voice, .file)

  /// A whistle thread that receives `kinds`, up to 100 MiB.
  nonisolated static func receives(_ kinds: AttachmentKind...) -> PeerAttachmentSupport {
    .supported(receive: Set(kinds), maxBytes: 104_857_600)
  }

  /// A loaded direct chat with Alice: Android's `directViewModel()`. `open` counts the streams
  /// another stub keeps open.
  func directViewModel(open: Int = 0) async -> ChatViewModel {
    stubConversation(Self.didConversation())
    return await appearedViewModel(open: open)
  }

  /// A view model whose screen has appeared and whose loading settled, with `open` streams still
  /// followed.
  func appearedViewModel(open: Int) async -> ChatViewModel {
    let viewModel = makeViewModel()
    viewModel.onAppear()
    #expect(await waitUntil { viewModel.state.conversation != nil })
    #expect(await settle(viewModel, open: open))
    return viewModel
  }

  /// Holds `item` through the classifier, as a pick of the kind the sheet decided, named and sized
  /// as given: Android's `holdOne(...)`.
  func hold(
    _ viewModel: ChatViewModel, _ item: OutgoingAttachment, fromPhotoPicker: Bool,
    displayName: String? = nil, size: Int64? = nil, open: Int = 0
  ) async {
    classifyPickedAttachments.stub(
      ClassifiedPicks(
        items: [ClassifiedPick(item: item, displayName: displayName, size: size)], tooLarge: []))
    if fromPhotoPicker {
      viewModel.onPhotosPicked([item.sourceUri])
    } else {
      viewModel.onDocumentsPicked([item.sourceUri])
    }
    #expect(await settle(viewModel, open: open))
  }

  /// Answers every pick with its sources as plain files, unnamed and unsized.
  func classifyEveryPickAsFile() {
    classifyPickedAttachments.stub(answer: { params in
      ClassifiedPicks(
        items: params.uris.map {
          ClassifiedPick(
            item: OutgoingAttachment(sourceUri: $0, kind: .file), displayName: nil, size: nil)
        },
        tooLarge: [])
    })
  }

  /// Keeps every captured frame as `TestSources.capture`.
  func keepEveryFrame() {
    capturedPhotos.stub { $0.keep = { _, _ in TestSources.capture } }
  }

  /// `count` documents, each its own source under `TestSources.document`.
  nonisolated static func documents(_ count: Int, tag: String = "") -> [String] {
    (0..<count).map { "\(TestSources.document)/\(tag)\($0)" }
  }
}
