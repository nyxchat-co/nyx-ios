import CoreGraphics
import Foundation
import NyxTestSupport
import SwiftUI
import Testing
import UIKit
import os

@testable import NyxDesignSystem

/// `RemoteImageLoading` in the environment: the design system fetches nothing of its own, so a
/// picture loads only through the loader the composition root sets.
@MainActor
@Suite(.timeLimit(.minutes(1)))
struct RemoteImageLoadingTests {
  private struct NoImage: RemoteImageLoading {
    func image(at url: URL, maxPixelSize: CGFloat) async -> CGImage? { nil }
  }

  @Test("no loader is set by default, so no picture is fetched")
  func defaultsToNone() {
    #expect(EnvironmentValues().remoteImageLoader == nil)
  }

  @Test("a loader the composition root sets is the one the views read")
  func setsALoader() {
    var values = EnvironmentValues()
    values.remoteImageLoader = NoImage()

    #expect(values.remoteImageLoader != nil)
  }

  @Test("a loader that keeps nothing has nothing at once")
  func keepsNothingByDefault() {
    #expect(NoImage().cachedImage(at: Self.url, maxPixelSize: 40) == nil)
  }

  // MARK: - What a picture in memory draws

  private static let url =
    URL(string: "https://mediator.nyxchat.co/orgs/acme/logo.png") ?? URL(filePath: "/")

  private static func picture() -> CGImage? {
    let format = UIGraphicsImageRendererFormat()
    format.scale = 1
    return UIGraphicsImageRenderer(size: CGSize(width: 8, height: 8), format: format)
      .image { context in
        UIColor.red.setFill()
        context.fill(CGRect(x: 0, y: 0, width: 8, height: 8))
      }.cgImage
  }

  /// A loader with `kept` in memory, which counts the fetches it is asked for.
  private final class KeepingLoader: RemoteImageLoading, @unchecked Sendable {
    let kept: CGImage?
    let fetches = OSAllocatedUnfairLock(initialState: 0)

    init(kept: CGImage?) { self.kept = kept }

    func image(at url: URL, maxPixelSize: CGFloat) async -> CGImage? {
      fetches.withLock { $0 += 1 }
      return nil
    }

    func cachedImage(at url: URL, maxPixelSize: CGFloat) -> CGImage? { kept }
  }

  /// The outcomes `RemoteImage` reports for the picture at `url` in a window over `loader`.
  private static func outcomes(_ loader: KeepingLoader) async -> [Bool] {
    let reported = OSAllocatedUnfairLock<[Bool]>(initialState: [])
    let host = WindowHost(
      RemoteImage(url: url, size: 40, label: nil) { loaded in
        reported.withLock { $0.append(loaded) }
      }
      .environment(\.remoteImageLoader, loader))
    host.show()
    await waitUntil { !reported.withLock { $0 }.isEmpty }
    host.hide()
    return reported.withLock { $0 }
  }

  @Test("a picture in memory is shown at once and sends no request")
  func aKeptPictureSendsNothing() async throws {
    let loader = KeepingLoader(kept: try #require(Self.picture()))

    #expect(await Self.outcomes(loader) == [true])
    #expect(loader.fetches.withLock { $0 } == 0)
  }

  @Test("a picture not in memory is fetched")
  func anUnkeptPictureIsFetched() async {
    let loader = KeepingLoader(kept: nil)

    // The loader has nothing to give, so the one fetch fails
    #expect(await Self.outcomes(loader) == [false])
    #expect(loader.fetches.withLock { $0 } == 1)
  }
}
