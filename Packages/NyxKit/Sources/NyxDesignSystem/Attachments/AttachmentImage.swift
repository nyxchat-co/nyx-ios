import NyxDomain
import SwiftUI

private struct AttachmentImageLoaderKey: EnvironmentKey {
  static let defaultValue: (any AttachmentImageLoading)? = nil
}

extension EnvironmentValues {
  /// What attachment pictures are decoded with (`docs/protocols/attachments.md`, "On the device"):
  /// the attachment layer's loader, which the composition root sets, as nyx-android's Coil
  /// `ImageLoader` carries the attachment fetcher. Nil until it is set, when no picture loads and
  /// each tile keeps its placeholder.
  public var attachmentImageLoader: (any AttachmentImageLoading)? {
    get { self[AttachmentImageLoaderKey.self] }
    set { self[AttachmentImageLoaderKey.self] = newValue }
  }
}

/// A picture of an attachment, the item's content or its thumbnail, cropped to fill its frame or,
/// with `contentMode` `.fit`, fitted inside it: nyx-android's `AsyncImage` over an
/// `AttachmentImageRef`, `ContentScale.Crop` or `ContentScale.Fit`. It decodes through the
/// environment's `attachmentImageLoader` at the size the frame needs, and reports the outcome once
/// per `ref`: `onSuccess` when it is drawn, `onError` with the loader's error when it is not.
/// Nothing is drawn while it loads or after a failure, so the frame's own fill shows.
public struct AttachmentImage: View {
  let ref: AttachmentImageRef
  let label: String?
  let contentMode: ContentMode
  let onSuccess: () -> Void
  let onError: (any Error) -> Void

  @Environment(\.attachmentImageLoader) private var loader
  @Environment(\.displayScale) private var displayScale
  @State private var image: CGImage?

  /// - Parameters:
  ///   - label: what VoiceOver reads for the picture; nil leaves it silent, as a null
  ///     `contentDescription` does.
  ///   - contentMode: `.fill` crops the picture to its frame, as the tiles draw it; `.fit` shows
  ///     it whole, as the viewer does.
  public init(
    ref: AttachmentImageRef,
    label: String?,
    contentMode: ContentMode = .fill,
    onSuccess: @escaping () -> Void = {},
    onError: @escaping (any Error) -> Void = { _ in }
  ) {
    self.ref = ref
    self.label = label
    self.contentMode = contentMode
    self.onSuccess = onSuccess
    self.onError = onError
  }

  public var body: some View {
    GeometryReader { proxy in
      let side = max(proxy.size.width, proxy.size.height)
      ZStack {
        if let image {
          Image(decorative: image, scale: displayScale)
            .resizable()
            .aspectRatio(contentMode: contentMode)
            .frame(width: proxy.size.width, height: proxy.size.height)
            .clipped()
            .accessibilityLabelOrHidden(label)
        }
      }
      .task(id: ref) {
        image = nil
        guard let loader else { return }
        let maxPixelSize = max(Int((side * displayScale).rounded(.up)), 1)
        do {
          let decoded = try await loader.image(for: ref, maxPixelSize: maxPixelSize)
          guard !Task.isCancelled else { return }
          image = decoded
          onSuccess()
        } catch is CancellationError {
          // The tile left the screen, or its item changed: nothing to report
        } catch {
          guard !Task.isCancelled else { return }
          onError(error)
        }
      }
    }
  }
}
