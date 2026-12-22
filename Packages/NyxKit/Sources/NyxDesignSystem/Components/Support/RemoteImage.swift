import CoreGraphics
import SwiftUI

/// Fetches the pictures of avatars and organisation logos for `RemoteImage`: the design system
/// draws them and fetches nothing itself. The composition root sets the one loader of the app
/// (`EnvironmentValues.remoteImageLoader`), which fetches from the mediator's origin alone, over
/// Tor, and decodes behind the attachments' caps (`OrgLogoFetcher`). Where no
/// loader is set, a picture is not fetched and its initials are shown: nothing here reaches the
/// network of its own accord.
public protocol RemoteImageLoading: Sendable {
  /// The image at `url`, decoded to at most `maxPixelSize` pixels along its longer side, or nil
  /// when `url` is not one this loader fetches, the request fails or the bytes are no image.
  func image(at url: URL, maxPixelSize: CGFloat) async -> CGImage?

  /// What `image(at:maxPixelSize:)` would give for `url` when this loader has it in memory, and
  /// nil when it does not. Sends nothing.
  func cachedImage(at url: URL, maxPixelSize: CGFloat) -> CGImage?
}

extension RemoteImageLoading {
  /// A loader that keeps nothing has nothing to give at once.
  public func cachedImage(at url: URL, maxPixelSize: CGFloat) -> CGImage? { nil }
}

private struct RemoteImageLoaderKey: EnvironmentKey {
  static let defaultValue: (any RemoteImageLoading)? = nil
}

extension EnvironmentValues {
  /// The app's `RemoteImageLoading`, which the composition root sets. Nil until it is set, when
  /// no picture is fetched.
  public var remoteImageLoader: (any RemoteImageLoading)? {
    get { self[RemoteImageLoaderKey.self] }
    set { self[RemoteImageLoaderKey.self] = newValue }
  }
}

/// A picture loaded through the environment's `RemoteImageLoading`, cropped to fill a `size`
/// square, as Coil's `AsyncImage` with `ContentScale.Crop`. It draws nothing until the picture is
/// in, and reports whether it loaded through `onResult`; with no loader in the environment it
/// reports a failure at once. A picture the loader has in memory is drawn without the picture
/// before it, or an empty frame, being shown first.
///
/// VoiceOver reads it as an image labelled `label`, or skips it when `label` is nil.
struct RemoteImage: View {
  let url: URL
  let size: CGFloat
  let label: String?
  let onResult: (Bool) -> Void

  @State private var image: CGImage?
  @Environment(\.displayScale) private var displayScale
  @Environment(\.remoteImageLoader) private var loader

  var body: some View {
    ZStack {
      if let image {
        Image(decorative: image, scale: displayScale)
          .resizable()
          .scaledToFill()
      }
    }
    .frame(width: size, height: size)
    .clipped()
    .accessibilityElement()
    .accessibilityLabelOrHidden(label)
    .accessibilityAddTraits(.isImage)
    .task(id: url) {
      let maxPixelSize = size * displayScale
      if let kept = loader?.cachedImage(at: url, maxPixelSize: maxPixelSize) {
        image = kept
        onResult(true)
        return
      }
      image = nil
      let loaded = await loader?.image(at: url, maxPixelSize: maxPixelSize)
      guard !Task.isCancelled else {
        return
      }
      image = loaded
      onResult(loaded != nil)
    }
  }
}
