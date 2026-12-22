import CoreGraphics
import Foundation
import ImageIO
import NyxDomain
import NyxL10n
import SwiftUI
import os

/// The picture of an image item: a still as `AttachmentImage` draws it, an animated one playing
/// and looping in place. nyx-android's `AttachmentPicture`.
///
/// Leaving the screen stops an animation, so one scrolled out of the list or paged away from in
/// the viewer is paused. With Reduce Motion on it shows its first frame under a play badge, and
/// plays once the badge is tapped.
public struct AttachmentPicture: View {
  let ref: AttachmentImageRef
  let animated: Bool
  let label: String?
  let contentMode: ContentMode
  let onBubble: NyxColor
  let onSuccess: () -> Void
  let onError: (any Error) -> Void

  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @State private var played = false

  public init(
    ref: AttachmentImageRef,
    animated: Bool,
    label: String?,
    contentMode: ContentMode = .fill,
    onBubble: NyxColor,
    onSuccess: @escaping () -> Void = {},
    onError: @escaping (any Error) -> Void = { _ in }
  ) {
    self.ref = ref
    self.animated = animated
    self.label = label
    self.contentMode = contentMode
    self.onBubble = onBubble
    self.onSuccess = onSuccess
    self.onError = onError
  }

  public var body: some View {
    if animated {
      let playing = !reduceMotion || played
      ZStack {
        if playing {
          AnimatedAttachmentImage(
            ref: ref, label: label, contentMode: contentMode, onSuccess: onSuccess,
            onError: onError)
        } else {
          AttachmentImage(
            ref: AttachmentImageRef.animated(ref.attachmentId, playing: false), label: label,
            contentMode: contentMode, onSuccess: onSuccess, onError: onError)
          Button {
            played = true
          } label: {
            NyxIconView(icon: .playerPlayFilled, size: NyxDimensions.attachmentOverlayIconSize)
              .foregroundStyle(onBubble)
              .frame(width: NyxDimensions.minTouchTarget, height: NyxDimensions.minTouchTarget)
              .background(
                onBubble.copy(alpha: AttachmentBubbleDefaults.controlAlpha), in: Circle())
          }
          .buttonStyle(.plain)
          .accessibilityLabel(L10n.string(.attachmentActionPlayAnimation))
        }
      }
      .onChange(of: ref) { played = false }
    } else {
      AttachmentImage(
        ref: ref, label: label, contentMode: contentMode, onSuccess: onSuccess, onError: onError)
    }
  }
}

/// An animated item playing, frame by frame, through ImageIO (`CGAnimateImageDataWithBlock`),
/// which owns the frame timing and the looping. The bytes are the loader's sanitized animation,
/// held in memory only: nothing is written to a file for ImageIO.
private struct AnimatedAttachmentImage: View {
  let ref: AttachmentImageRef
  let label: String?
  let contentMode: ContentMode
  let onSuccess: () -> Void
  let onError: (any Error) -> Void

  @Environment(\.attachmentImageLoader) private var loader
  @Environment(\.displayScale) private var displayScale
  @State private var player = AnimationPlayer()

  var body: some View {
    GeometryReader { proxy in
      ZStack {
        if let frame = player.frame {
          Image(decorative: frame, scale: displayScale)
            .resizable()
            .aspectRatio(contentMode: contentMode)
            .frame(width: proxy.size.width, height: proxy.size.height)
            .clipped()
            .accessibilityLabelOrHidden(label)
        }
      }
    }
    .task(id: ref) {
      guard let loader else { return }
      do {
        let data = try await loader.animation(for: ref)
        guard !Task.isCancelled else { return }
        if player.play(data) == noErr {
          onSuccess()
        } else {
          onError(AttachmentViewError(.undecodable))
        }
      } catch is CancellationError {
        // The tile left the screen, or its item changed: nothing to report
      } catch {
        guard !Task.isCancelled else { return }
        onError(error)
      }
    }
    // An animation that leaves the screen stops, and the next appearance loads it again
    .onDisappear { player.stop() }
  }
}

/// Runs one animation at a time and keeps the frame it is on. A frame delivered after `stop()`, or
/// after another `play(_:)`, is dropped.
@MainActor
@Observable
private final class AnimationPlayer {
  private(set) var frame: CGImage?
  private var run: Run?

  /// Starts `data`, and returns ImageIO's status for it: `noErr` once it plays. A canvas past
  /// `maxPlayedPixels` is not played, ImageIO decoding every frame at its full size; its first
  /// frame is shown, capped, instead.
  func play(_ data: Data) -> OSStatus {
    stop()
    if Self.pixelCount(of: data) > Self.maxPlayedPixels {
      frame = Self.firstFrame(of: data)
      return frame == nil ? Self.failure : noErr
    }
    let run = Run()
    self.run = run
    let show: @Sendable (CGImage) -> Void = { [weak self] image in
      DispatchQueue.main.async {
        MainActor.assumeIsolated {
          if !run.isStopped { self?.frame = image }
        }
      }
    }
    let handler: @Sendable (Int, CGImage, UnsafeMutablePointer<Bool>) -> Void = {
      _, image, stop in
      if run.isStopped {
        stop.pointee = true
      } else {
        show(image)
      }
    }
    return CGAnimateImageDataWithBlock(data as CFData, nil, handler)
  }

  private static let maxPlayedPixels = 4_000_000
  private static let cappedFrameSide = 1_536
  private static let failure: OSStatus = -50

  private static func pixelCount(of data: Data) -> Int {
    guard let source = CGImageSourceCreateWithData(data as CFData, nil),
      let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
      let width = properties[kCGImagePropertyPixelWidth] as? Int,
      let height = properties[kCGImagePropertyPixelHeight] as? Int
    else { return Int.max }
    return width * height
  }

  private static func firstFrame(of data: Data) -> CGImage? {
    guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
    let options: [CFString: Any] = [
      kCGImageSourceCreateThumbnailFromImageAlways: true,
      kCGImageSourceCreateThumbnailWithTransform: true,
      kCGImageSourceThumbnailMaxPixelSize: cappedFrameSide,
    ]
    return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
  }

  func stop() {
    run?.stop()
    run = nil
  }
}

/// Whether one animation is still wanted, readable from the thread ImageIO delivers frames on.
private final class Run: Sendable {
  private let stopped = OSAllocatedUnfairLock(initialState: false)

  var isStopped: Bool { stopped.withLock { $0 } }

  func stop() {
    stopped.withLock { $0 = true }
  }
}
