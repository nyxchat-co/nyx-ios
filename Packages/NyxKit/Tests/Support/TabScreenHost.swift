import NyxDesignSystem
import SwiftUI
import UIKit

/// A tab in a window of a phone's size, scrolled as a finger would leave it and read back as it is
/// drawn: how tall the title's letters stand says whether the header is large or small.
@MainActor
public final class TabScreenHost {
  public static let size = CGSize(width: 390, height: 700)

  private let window = UIWindow(frame: CGRect(origin: .zero, size: size))
  private let controller: UIHostingController<AnyView>

  /// With `statusBar` the window keeps a phone's inset at the top, as the running app has it; else
  /// the header starts at the top of the picture.
  public init(_ content: some View, statusBar: Bool = false) {
    window.overrideUserInterfaceStyle = .dark
    controller = UIHostingController(rootView: AnyView(content.nyxTheme()))
    if !statusBar { controller.safeAreaRegions = [] }
    window.rootViewController = controller
    window.makeKeyAndVisible()
    if statusBar {
      controller.additionalSafeAreaInsets.top = max(0, 59 - window.safeAreaInsets.top)
    }
    settle()
  }

  public func settle() {
    for _ in 0..<6 {
      controller.view.setNeedsLayout()
      controller.view.layoutIfNeeded()
      RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.05))
    }
  }

  /// The tab's list: the tallest scroll view, as a row of filters is one too.
  public var list: UIScrollView? {
    Self.scrollViews(in: controller.view).max { $0.bounds.height < $1.bounds.height }
  }

  /// How far the list is past its top.
  public var scrolled: CGFloat {
    guard let list else { return 0 }
    return list.contentOffset.y + list.adjustedContentInset.top
  }

  /// Leaves the list `distance` points past its top.
  public func scroll(to distance: CGFloat) {
    guard let list else { return }
    list.setContentOffset(
      CGPoint(x: 0, y: distance - list.adjustedContentInset.top), animated: false)
    settle()
  }

  /// The height of the first run of ink from the top on the leading side: the title's letters.
  public var titleInkHeight: Int {
    let rows = inkRows(leading: 0, trailing: 240)
    guard let first = rows.first else { return 0 }
    var last = first
    // The dot of an i stands a few points off its stem
    for row in rows.dropFirst() {
      guard row - last <= 6 else { break }
      last = row
    }
    return last - first + 1
  }

  /// The first unbroken run of rows below `below` that holds ink between `leading` and `trailing`.
  public func inkRun(leading: Int, trailing: Int, below: Int = 0) -> ClosedRange<Int>? {
    let rows = inkRows(leading: leading, trailing: trailing).filter { $0 >= below }
    guard let first = rows.first else { return nil }
    var last = first
    for row in rows.dropFirst() {
      guard row == last + 1 else { break }
      last = row
    }
    return first...last
  }

  /// The first row from the top that holds ink between `leading` and `trailing`.
  public func firstInk(leading: Int, trailing: Int, below: Int = 0) -> Int? {
    inkRows(leading: leading, trailing: trailing).first { $0 >= below }
  }

  public var picture: UIImage {
    let format = UIGraphicsImageRendererFormat()
    format.scale = 1
    return UIGraphicsImageRenderer(size: Self.size, format: format).image { context in
      window.layer.render(in: context.cgContext)
    }
  }

  /// The rows of the picture that differ from the background, which the bottom right corner shows.
  private func inkRows(leading: Int, trailing: Int) -> [Int] {
    guard let image = picture.cgImage else { return [] }
    let width = image.width
    let height = image.height
    var pixels = [UInt8](repeating: 0, count: width * height * 4)
    guard
      let context = CGContext(
        data: &pixels, width: width, height: height, bitsPerComponent: 8,
        bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(),
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
    else { return [] }
    context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
    let background = (height * width - 1) * 4
    return (0..<height).filter { row in
      (leading..<min(trailing, width)).contains { column in
        let offset = (row * width + column) * 4
        return (0..<3).contains { channel in
          abs(Int(pixels[offset + channel]) - Int(pixels[background + channel])) > 60
        }
      }
    }
  }

  private static func scrollViews(in view: UIView) -> [UIScrollView] {
    let own = (view as? UIScrollView).map { [$0] } ?? []
    return own + view.subviews.flatMap { scrollViews(in: $0) }
  }
}
