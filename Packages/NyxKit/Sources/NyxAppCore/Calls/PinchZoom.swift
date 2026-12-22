import SwiftUI

/// How far a picture is zoomed about its centre and how far it is moved.
struct Zoom: Equatable {
  static let maxScale: CGFloat = 5

  var scale: CGFloat = 1
  var offset: CGSize = .zero

  /// Zooms by `factor` and moves by `pan`; the picture never leaves a box of `size` and never
  /// shrinks below it.
  func applying(factor: CGFloat, pan: CGSize, in size: CGSize) -> Zoom {
    let next = min(max(scale * factor, 1), Self.maxScale)
    let reachX = size.width * (next - 1) / 2
    let reachY = size.height * (next - 1) / 2
    return Zoom(
      scale: next,
      offset: CGSize(
        width: min(max(offset.width + pan.width, -reachX), reachX),
        height: min(max(offset.height + pan.height, -reachY), reachY)))
  }
}

/// Pinch zooms `content` in, a drag moves it and a double tap puts it back. While `isEnabled` is
/// false the content stays as it is.
struct PinchZoom<Content: View>: View {
  let isEnabled: Bool
  @ViewBuilder let content: Content

  @State private var zoom = Zoom()
  @State private var lastMagnification: CGFloat = 1
  @State private var lastTranslation: CGSize = .zero

  var body: some View {
    GeometryReader { proxy in
      content
        .frame(width: proxy.size.width, height: proxy.size.height)
        .scaleEffect(zoom.scale)
        .offset(zoom.offset)
        .contentShape(Rectangle())
        .gesture(
          MagnifyGesture()
            .onChanged { value in
              zoom = zoom.applying(
                factor: value.magnification / lastMagnification, pan: .zero, in: proxy.size)
              lastMagnification = value.magnification
            }
            .onEnded { _ in lastMagnification = 1 },
          isEnabled: isEnabled
        )
        .simultaneousGesture(
          DragGesture()
            .onChanged { value in
              let change = CGSize(
                width: value.translation.width - lastTranslation.width,
                height: value.translation.height - lastTranslation.height)
              zoom = zoom.applying(factor: 1, pan: change, in: proxy.size)
              lastTranslation = value.translation
            }
            .onEnded { _ in lastTranslation = .zero },
          isEnabled: isEnabled
        )
        .onTapGesture(count: 2) { if isEnabled { zoom = Zoom() } }
    }
    .clipped()
    .onChange(of: isEnabled) { _, _ in zoom = Zoom() }
  }
}
