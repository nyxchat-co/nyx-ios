import FeatureChat
import Foundation
import PhotosUI
import UniformTypeIdentifiers

/// The attach sheet's pick staging (`AttachmentPickStaging`, `docs/parity.md`, Chat pickers): each
/// pick the system pickers hand back is kept as a copy of `PickedFiles`, and the view model gets
/// its source URI, in pick order, leaving out a pick that could not be kept.
///
/// - The photo picker's item is read as a file of its first image or movie type, the original the
///   picker hands over, and copied before the picker deletes it. Its name is the one the picker
///   suggests, with the type's extension.
/// - The document picker's files are copies the picker made for the app, which are moved in, under
///   the names they had.
///
/// The files are read and copied away from the main actor. The view model hands back what no
/// selection holds any more (`discard(sourceUri:)`).
@MainActor
public final class SystemPickStaging: AttachmentPickStaging {
  private let files: PickedFiles

  public init(files: PickedFiles) {
    self.files = files
  }

  public func stagePhotos(_ results: [PHPickerResult]) async -> [String] {
    await stage(providers: results.map(\.itemProvider))
  }

  /// The photo picker's items, by their providers.
  func stage(providers: [NSItemProvider]) async -> [String] {
    var uris: [String] = []
    for provider in providers {
      if let uri = await Self.stage(provider, into: files) { uris.append(uri) }
    }
    return uris
  }

  public func stageDocuments(_ urls: [URL]) async -> [String] {
    await Self.keep(documents: urls, into: files)
  }

  public func stagePasted(_ data: Data, pathExtension: String) async -> String? {
    await Self.keep(pasted: data, pathExtension: pathExtension, into: files)
  }

  /// Writes the pasted image into `files`, away from the main actor.
  @concurrent
  private nonisolated static func keep(
    pasted data: Data, pathExtension: String, into files: PickedFiles
  )
    async -> String?
  {
    let generation = files.generation
    guard let file = try? files.writeForStaging(data, pathExtension: pathExtension) else {
      return nil
    }
    return files.keep(
      movingFrom: file, generation: generation, displayName: "image." + pathExtension,
      mediaType: PickedFiles.mediaType(of: nil, pathExtension: pathExtension))
  }

  public func discard(sourceUri: String) {
    files.discard(sourceUri)
  }

  /// Moves the document picker's copies into `files`, away from the main actor.
  @concurrent
  private nonisolated static func keep(documents urls: [URL], into files: PickedFiles) async
    -> [String]
  {
    let generation = files.generation
    return urls.compactMap { url in
      files.keep(
        movingFrom: url, generation: generation, displayName: url.lastPathComponent,
        mediaType: PickedFiles.mediaType(of: nil, pathExtension: url.pathExtension))
    }
  }

  /// Copies the file of `provider`'s first image or movie type into `files`; nil when it has none
  /// or it cannot be read. The provider calls its handler on a queue of its own, once, where the
  /// file is copied.
  private static func stage(_ provider: NSItemProvider, into files: PickedFiles) async -> String? {
    guard let type = mediaType(of: provider) else { return nil }
    let generation = files.generation
    let suggestedName = provider.suggestedName
    return await withCheckedContinuation { (continuation: CheckedContinuation<String?, Never>) in
      _ = provider.loadFileRepresentation(for: type, openInPlace: false) { url, _, _ in
        guard let url else {
          continuation.resume(returning: nil)
          return
        }
        let pathExtension =
          url.pathExtension.isEmpty ? (type.preferredFilenameExtension ?? "") : url.pathExtension
        guard let copy = try? files.copyForStaging(url, pathExtension: pathExtension) else {
          continuation.resume(returning: nil)
          return
        }
        continuation.resume(
          returning: files.keep(
            movingFrom: copy, generation: generation,
            displayName: displayName(suggestedName, pathExtension: pathExtension, file: url),
            mediaType: PickedFiles.mediaType(of: type, pathExtension: pathExtension)))
      }
    }
  }

  /// The first of `provider`'s types that is an image or a movie: with the picker's `.current`
  /// representation, the original's.
  nonisolated static func mediaType(of provider: NSItemProvider) -> UTType? {
    provider.registeredContentTypes.first { $0.conforms(to: .image) || $0.conforms(to: .movie) }
  }

  /// The name the picker suggests, with `pathExtension` when it has none, or the file's own.
  nonisolated static func displayName(_ suggested: String?, pathExtension: String, file: URL)
    -> String
  {
    guard let suggested, !suggested.isEmpty else { return file.lastPathComponent }
    if pathExtension.isEmpty || !(suggested as NSString).pathExtension.isEmpty { return suggested }
    return suggested + "." + pathExtension
  }
}
