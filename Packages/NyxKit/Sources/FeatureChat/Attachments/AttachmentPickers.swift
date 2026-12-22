import NyxDomain
import NyxFoundation
import PhotosUI
import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// A picker the attach sheet opens (`docs/protocols/attachments.md`, "On the device"): the photo
/// picker, for photos and, where a peer receives them, videos; or the document picker, for any
/// file. nyx-android's `PickMultipleVisualMedia` and `OpenMultipleDocuments` launches.
public enum AttachmentPickerRequest: Hashable, Identifiable {
  case photos(offersVideo: Bool)
  case documents

  /// What the photo picker shows: Android's `ImageAndVideo` and `ImageOnly`.
  public enum PhotoMedia: Hashable {
    case imagesAndVideos
    case imagesOnly
  }

  public var id: Self { self }

  /// At most a descriptor's worth of items: `SendAttachmentsUseCase.MAX_ITEMS`.
  public var selectionLimit: Int { SendAttachmentsUseCase.maxItems }

  /// What the photo picker shows; nil for the document picker.
  public var photoMedia: PhotoMedia? {
    guard case .photos(let offersVideo) = self else { return nil }
    return offersVideo ? .imagesAndVideos : .imagesOnly
  }

  /// The document types the document picker offers: any file, Android's `*/*`; empty for the
  /// photo picker.
  public var documentTypes: [UTType] {
    self == .documents ? [.item] : []
  }
}

/// Turns what a system picker handed back into the source URIs the chat's view model reads
/// (`ChatViewModel.onPhotosPicked(_:)`, `onDocumentsPicked(_:)`), in pick order, leaving out a pick
/// that cannot be read. The composition root wires it to the attachment layer, which keeps each
/// pick where a send can read it until it is prepared, as Android's persistable grants keep a
/// document readable.
///
/// Each pick it keeps is a plaintext copy of its own in the app's container, where Android's is a
/// URI its provider owns, so each one goes again once nothing needs it. The view model hands back
/// every pick no selection holds any more (`discard(sourceUri:)`): a chip removed, a pick the
/// selection refused, the chat gone. A pick that went with a message is the attachment layer's to
/// delete once its item is encrypted, when the preparer gives its source back
/// (`AttachmentSources.releaseGrant(_:)`); and the composition root empties where the copies are
/// kept at the app lock, at every start and at a logout, as `tmp/` is (`docs/parity.md`, Chat
/// pickers).
@MainActor
public protocol AttachmentPickStaging: AnyObject {
  /// The photo picker's results.
  func stagePhotos(_ results: [PHPickerResult]) async -> [String]

  /// The document picker's files, copies the picker made for the app, which are the staging's
  /// from then on: it keeps the ones it stages and deletes the rest.
  func stageDocuments(_ urls: [URL]) async -> [String]

  /// An animated image the keyboard or the pasteboard handed over, kept as a copy of its own;
  /// nil when it could not be kept.
  func stagePasted(_ data: Data, pathExtension: String) async -> String?

  /// Deletes the copy `sourceUri` names, a pick this staging returned; nothing for any other URI.
  func discard(sourceUri: String)
}

/// Builds the system picker for a request and reports its picks as source URIs: the seam between
/// the chat screen and PhotosUI and `UIDocumentPickerViewController`, so the screen's tests never
/// open a system picker.
@MainActor
public protocol AttachmentPicking: AnyObject {
  /// The picker `request` opens. `onFinished` is called once the user is done with it, so the
  /// screen can take it away, with whether picks are being staged now, which can take a while (a
  /// photo still in iCloud, a long video); `onPicked` once with the staged picks after that, empty
  /// when the user backed out or nothing could be staged.
  func makePicker(
    for request: AttachmentPickerRequest,
    onFinished: @escaping @MainActor (_ staging: Bool) -> Void,
    onPicked: @escaping @MainActor ([String]) -> Void
  ) -> UIViewController
}

/// `AttachmentPicking` over the system's pickers: `PHPickerViewController` with no photo library
/// access, so it needs no permission, as Android's Photo Picker needs no storage permission; and
/// `UIDocumentPickerViewController`, which copies the picks for the app. `staging` turns what they
/// hand back into source URIs; without it nothing is picked, and the document picker's copies are
/// deleted at once. It keeps each picker's delegate until the picker reports, so its owner holds
/// it for as long as the screen that shows its pickers.
@MainActor
public final class SystemAttachmentPicking: AttachmentPicking {
  private let staging: (any AttachmentPickStaging)?
  private var delegates: [ObjectIdentifier: PickerDelegate] = [:]
  private let log = NyxLog(.attachments)

  public init(staging: (any AttachmentPickStaging)?) {
    self.staging = staging
  }

  public func makePicker(
    for request: AttachmentPickerRequest,
    onFinished: @escaping @MainActor (_ staging: Bool) -> Void,
    onPicked: @escaping @MainActor ([String]) -> Void
  ) -> UIViewController {
    let delegate = PickerDelegate(
      staging: staging, log: log, onFinished: onFinished, onPicked: onPicked)
    let controller: UIViewController
    if let media = request.photoMedia {
      var configuration = PHPickerConfiguration()
      configuration.selectionLimit = request.selectionLimit
      configuration.filter =
        switch media {
        case .imagesAndVideos: .any(of: [.images, .videos])
        case .imagesOnly: .images
        }
      // The original file, as the photo picker of Android hands over
      configuration.preferredAssetRepresentationMode = .current
      configuration.selection = .ordered
      let picker = PHPickerViewController(configuration: configuration)
      picker.delegate = delegate
      controller = picker
    } else {
      let picker = UIDocumentPickerViewController(
        forOpeningContentTypes: request.documentTypes, asCopy: true)
      picker.allowsMultipleSelection = true
      picker.delegate = delegate
      controller = picker
    }
    // The picker holds its delegate weakly: this keeps it until the picker reports
    let key = ObjectIdentifier(controller)
    delegates[key] = delegate
    delegate.onDone = { [weak self] in self?.delegates[key] = nil }
    return controller
  }
}

/// The delegate of one system picker: stages its picks and reports them once.
@MainActor
private final class PickerDelegate: NSObject, PHPickerViewControllerDelegate,
  UIDocumentPickerDelegate
{
  private let staging: (any AttachmentPickStaging)?
  private let log: NyxLog
  private let onFinished: @MainActor (_ staging: Bool) -> Void
  private let onPicked: @MainActor ([String]) -> Void
  var onDone: (() -> Void)?
  private var reported = false

  init(
    staging: (any AttachmentPickStaging)?, log: NyxLog,
    onFinished: @escaping @MainActor (_ staging: Bool) -> Void,
    onPicked: @escaping @MainActor ([String]) -> Void
  ) {
    self.staging = staging
    self.log = log
    self.onFinished = onFinished
    self.onPicked = onPicked
  }

  func picker(_ picker: PHPickerViewController, didFinishPicking results: [PHPickerResult]) {
    let staging = staging
    finish(picked: !results.isEmpty) { await staging?.stagePhotos(results) ?? [] }
  }

  func documentPicker(
    _ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]
  ) {
    let staging = staging
    finish(picked: !urls.isEmpty) {
      guard let staging else {
        // The picker's copies are the app's alone, and nothing will read them
        for url in urls { try? FileManager.default.removeItem(at: url) }
        return []
      }
      return await staging.stageDocuments(urls)
    }
  }

  func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) {
    finish(picked: false) { [] }
  }

  /// Reports the picker done, then stages what it handed back, `picked` when that is anything.
  private func finish(picked: Bool, _ stage: @escaping @MainActor () async -> [String]) {
    guard !reported else { return }
    reported = true
    onFinished(picked && staging != nil)
    if picked && staging == nil { log.warning("Picks dropped: no staging") }
    Task { @MainActor in
      let uris = await stage()
      onPicked(uris)
      onDone?()
    }
  }
}

/// Shows the picker `picking` builds for `request` in a sheet: the iOS stand-in for Android's
/// activity result launchers.
struct AttachmentPickerSheet: UIViewControllerRepresentable {
  let request: AttachmentPickerRequest
  let picking: any AttachmentPicking
  let onFinished: @MainActor (_ staging: Bool) -> Void
  let onPicked: @MainActor ([String]) -> Void

  func makeUIViewController(context: Context) -> UIViewController {
    picking.makePicker(for: request, onFinished: onFinished, onPicked: onPicked)
  }

  func updateUIViewController(_ controller: UIViewController, context: Context) {}
}
