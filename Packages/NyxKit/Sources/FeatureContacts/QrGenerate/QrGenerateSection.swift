import NyxDesignSystem
import NyxDomain
import NyxL10n
import SwiftUI
import UIKit

/// The Generate code tab of the New Contact screen.
///
/// The title over a square as wide as the column, at most 380 points, that shows the
/// spinner while the code is made, the code, or the error with Retry; under a code, the two ways to
/// share the invite side by side ("Share link", with a short text through the system share sheet,
/// and "Enter a code"), and one line with how long it works and the Refresh icon. The column scrolls when the
/// screen is too short for all of it. The tab calls the view model's `onAppear()` as it appears,
/// which starts the generation once the mediator connection is up.
public struct QrGenerateSection: View {
  @Environment(\.nyxTheme) private var theme
  @Environment(\.inAppNotifier) private var notifier
  @Environment(\.displayScale) private var displayScale
  @State private var knownFree = false
  /// The widest the square grows, `Modifier.widthIn(max = 380.dp)`.
  static let contentMaxSide: CGFloat = .ui(380)
  /// The spinner's side, `Modifier.size(48.dp)`.
  static let spinnerSize: CGFloat = .ui(48)
  /// The corner radius the code is clipped to.
  static let codeCornerRadius: CGFloat = .ui(24)

  /// The title: Bricolage Grotesque 24 at -1.2.
  static let titleStyle = NyxTypography.ambient.merging(
    fontFamily: .bricolageGrotesque, fontWeight: .normal, fontSize: .ui(24),
    letterSpacing: .ui(-1.2))
  /// The error title: 16 in the ambient Inter.
  /// The scanner's subtitle: Inter 16.
  static let subtitleStyle = NyxTypography.ambient.merging(
    fontFamily: .inter, fontWeight: .normal, fontSize: .ui(16))
  static let bodyStyle = NyxTypography.ambient.merging(fontSize: .ui(16))
  /// The generating text and the validity line: 14 in the ambient Inter.
  static let smallStyle = NyxTypography.ambient.merging(fontSize: .ui(14))

  /// The side of the square for a column `columnWidth` wide: as wide as the column, up to
  /// `contentMaxSide`.
  static func contentSide(columnWidth: CGFloat) -> CGFloat {
    min(columnWidth, contentMaxSide)
  }

  /// The side in points that draws each module of `image` as a whole number of screen pixels, the
  /// widest that fits `available` points. Without a module size to read, the available width.
  static func sharpSide(of image: CGImage, fitting available: CGFloat, scale: CGFloat) -> CGFloat {
    guard let module = modulePixels(of: image) else { return available }
    let modules = image.width / module
    let pixelsPerModule = max(1, Int(available * scale) / modules)
    return CGFloat(modules * pixelsPerModule) / scale
  }

  /// The pixels a module takes in a code `QrCodeGenerator` drew: it starts four modules in, so the
  /// first dark pixel on the diagonal is four modules from the corner. Nil for any other image.
  static func modulePixels(of image: CGImage) -> Int? {
    let bytesPerPixel = image.bitsPerPixel / 8
    guard bytesPerPixel >= 1, image.width == image.height,
      let data = image.dataProvider?.data, let bytes = CFDataGetBytePtr(data)
    else { return nil }
    let length = CFDataGetLength(data)
    for step in 0..<image.width {
      let offset = step * image.bytesPerRow + step * bytesPerPixel
      guard offset < length else { return nil }
      if bytes[offset] < 0x80 { return step > 0 && step % 4 == 0 ? step / 4 : nil }
    }
    return nil
  }

  /// What "Share link" hands to the share sheet: the invite text around `link`.
  static func shareText(forLink link: String) -> String {
    L10n.string(.inviteLinkShareText, link)
  }

  private let viewModel: QrGenerateViewModel
  private let onEnterCode: () -> Void

  /// `onEnterCode` opens the code entry sheet, which the screen around the tab owns.
  public init(viewModel: QrGenerateViewModel, onEnterCode: @escaping () -> Void) {
    self.viewModel = viewModel
    self.onEnterCode = onEnterCode
  }

  public var body: some View {
    let state = viewModel.state
    ScrollView {
      VStack(spacing: .ui(16)) {
        VStack(spacing: .ui(12)) {
          centered(
            L10n.string(.qrGenerateTitle), style: Self.titleStyle, color: theme.colors.content)
          centered(
            L10n.string(.qrGenerateSubtitle), style: Self.subtitleStyle,
            color: theme.colors.contentSecondary)
        }

        // A square as wide as the column allows: a fixed height left empty bands above and below
        // the code on a narrower phone and pushed the buttons off the screen.
        QrSquare {
          content(state)
        }

        if state.shouldShowQrCode {
          shareButtons(state)
          validForLine
          if knownFree {
            centered(
              L10n.string(.qrGenerateFreeNote), style: Self.smallStyle,
              color: theme.colors.contentSecondary)
          }
          wordCodeBlock(state)
        }
      }
      .frame(maxWidth: .infinity, alignment: .top)
      .padding(.horizontal, .ui(32))
      .padding(.vertical, .ui(16))
    }
    .scrollBounceBehavior(.basedOnSize)
    .maxScreenBrightness()
    .onAppear { viewModel.onAppear() }
    .task {
      knownFree = await viewModel.isKnownFree()
      for await _ in viewModel.subscriptionChanges() {
        knownFree = await viewModel.isKnownFree()
      }
    }
    .onReceive(
      NotificationCenter.default.publisher(for: UIApplication.userDidTakeScreenshotNotification)
    ) { _ in viewModel.onScreenshotTaken() }
    .sheet(item: shareBinding(state)) { link in
      ActivitySheet(items: [Self.shareText(forLink: link.value)])
        .presentationDetents([.medium, .large])
    }
  }

  /// What the share sheet is up for: the link the view model has marked as exported and put in
  /// its state, until the sheet is dismissed.
  private func shareBinding(_ state: QrGenerateUiState) -> Binding<SharedLink?> {
    Binding(
      get: { state.linkToShare.map(SharedLink.init) },
      set: { _ in viewModel.onLinkShareHandled() })
  }

  @ViewBuilder
  private func content(_ state: QrGenerateUiState) -> some View {
    if state.shouldShowLoading {
      VStack(spacing: .ui(12)) {
        // CircularProgressIndicator(color = Color.White, Modifier.size(48.dp))
        ProgressView()
          .progressViewStyle(.circular)
          .controlSize(.large)
          .tint(theme.colors.content.color)
          .frame(width: Self.spinnerSize, height: Self.spinnerSize)
        centered(
          L10n.string(
            state.isConnecting
              ? .connectionStripConnecting
              : state.isPreparingMailbox ? .maxAnonPreparing : .qrGenerateGenerating),
          style: Self.smallStyle,
          color: theme.colors.contentSecondary)
      }
    } else if state.shouldShowQrCode {
      if let image = state.qrCodeImage {
        // Whole screen pixels a module and no smoothing, so a camera sees sharp module edges
        GeometryReader { proxy in
          let side = Self.sharpSide(of: image, fitting: proxy.size.width, scale: displayScale)
          Image(decorative: image, scale: 1)
            .resizable()
            .interpolation(.none)
            .frame(width: side, height: side)
            .clipShape(RoundedRectangle(cornerRadius: Self.codeCornerRadius, style: .circular))
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(L10n.string(.contentDescQrCodeImage))
        .accessibilityAddTraits(.isImage)
      }
    } else if state.shouldShowError {
      VStack(spacing: .ui(12)) {
        centered(
          L10n.string(.qrGenerateErrorTitle), style: Self.bodyStyle, color: theme.colors.content)
        TextButton(action: viewModel.onRefreshCode) {
          Text(L10n.string(.qrGenerateRetry))
            .nyxTextStyle(NyxTypography.labelLarge)
            .foregroundStyle(theme.colors.content)
        }
      }
    }
  }

  /// "Share link" and "Enter a code" side by side. The link is marked as exported before the share
  /// sheet opens.
  private func shareButtons(_ state: QrGenerateUiState) -> some View {
    HStack(spacing: .ui(4)) {
      GlassButton(
        L10n.string(.qrGenerateShareLink), size: .medium, fillsWidth: true,
        enabled: !state.isPreparingShare, icon: nil, fitsOneLine: true
      ) { viewModel.onShareLink() }
      FlatButton(
        L10n.string(.wordCodeEnter), size: .medium, fillsWidth: true, fitsOneLine: true,
        action: onEnterCode)
    }
    .frame(maxWidth: Self.contentMaxSide)
  }

  /// The one-time word code under the QR code: eight words in two rows, in a box that copies them
  /// when tapped. It is a second invite of its own, so a scan of the QR code never uses it up.
  @ViewBuilder
  private func wordCodeBlock(_ state: QrGenerateUiState) -> some View {
    if state.isGeneratingCode {
      ProgressView().progressViewStyle(.circular).tint(theme.colors.content.color)
    } else if !state.wordCode.isEmpty {
      let words = state.wordCode.joined(separator: " ")
      Button {
        SensitivePasteboard.copy(words)
        notifier?.show(.backupPhraseCopied)
      } label: {
        WordCodeGrid(words: state.wordCode, textColor: theme.colors.content)
          .padding(.horizontal, GlassFieldStyle.horizontalPadding)
          .padding(.vertical, GlassFieldStyle.verticalPadding)
          .frame(maxWidth: Self.contentMaxSide)
          .glassFieldSurface()
          .contentShape(GlassFieldStyle.shape)
      }
      .buttonStyle(NyxPressStyle())
      .accessibilityElement(children: .ignore)
      .accessibilityLabel(L10n.string(.wordCodeWordsA11y, words))
    } else if state.codeLimited {
      centered(L10n.string(.wordCodeLimit), style: Self.smallStyle, color: theme.colors.errorText)
    } else if state.codeFailed {
      centered(
        L10n.string(.wordCodeUnavailable), style: Self.smallStyle, color: theme.colors.errorText)
    }
  }

  /// How long the invite works, and the way to a fresh code, on one line.
  private var validForLine: some View {
    HStack(spacing: .ui(4)) {
      centered(
        L10n.string(.qrGenerateValidFor), style: Self.smallStyle,
        color: theme.colors.contentSecondary)
      Button(action: { viewModel.onRefreshCode() }) {
        NyxIconView(icon: .refresh, size: .ui(20), label: L10n.string(.contentDescRefreshButton))
          .foregroundStyle(theme.colors.content)
          .frame(width: .ui(48), height: .ui(48))
          .contentShape(Rectangle())
      }
      .buttonStyle(NyxPressStyle())
      .disabled(viewModel.state.isGeneratingCode)
    }
  }

  /// A text centred on its lines, `textAlign = TextAlign.Center`.
  private func centered(_ text: String, style: NyxTextStyle, color: NyxColor) -> some View {
    Text(text)
      .nyxTextStyle(style)
      .foregroundStyle(color)
      .multilineTextAlignment(.center)
  }
}

/// The square of the code: as wide as the width it is offered, up to
/// `QrGenerateSection.contentMaxSide`, and as tall as it is wide, its content centred in it.
struct QrSquare: Layout {
  func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
    let side = QrGenerateSection.contentSide(
      columnWidth: proposal.width ?? QrGenerateSection.contentMaxSide)
    return CGSize(width: side, height: side)
  }

  func placeSubviews(
    in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()
  ) {
    for subview in subviews {
      subview.place(
        at: CGPoint(x: bounds.midX, y: bounds.midY), anchor: .center,
        proposal: ProposedViewSize(width: bounds.width, height: bounds.height))
    }
  }
}

/// The invite link the share sheet is up for.
private struct SharedLink: Identifiable {
  let value: String
  var id: String { value }
}

/// The eight words of the one-time code, four to a row. Every word is drawn at one size, the
/// largest from 18 down to 10 points at which the longest word still fits its cell, so no word is
/// cut off and none differs in size from the others.
private struct WordCodeGrid: View {
  let words: [String]
  let textColor: NyxColor

  private static let columns = 4
  private static let spacing: CGFloat = .ui(8)
  private static let style = NyxTypography.ambient.merging(
    fontFamily: .bricolageGrotesque, fontWeight: .normal, fontSize: .ui(18))

  @State private var width: CGFloat = 0
  /// One point, scaled with Dynamic Type as `nyxTextStyle(_:)` scales the style's size.
  @NyxScale(relativeTo: .body) private var point

  var body: some View {
    let style = Self.style.merging(fontSize: fittingSize)
    VStack(spacing: Self.spacing) {
      ForEach(0..<words.count / Self.columns, id: \.self) { row in
        HStack(spacing: Self.spacing) {
          ForEach(0..<Self.columns, id: \.self) { column in
            Text(words[row * Self.columns + column])
              .nyxTextStyle(style)
              .foregroundStyle(textColor)
              .lineLimit(1)
              .fixedSize(horizontal: true, vertical: false)
              .frame(maxWidth: .infinity)
          }
        }
      }
    }
    .frame(maxWidth: .infinity)
    .onGeometryChange(for: CGFloat.self) {
      $0.size.width
    } action: {
      width = $0
    }
  }

  /// The largest whole size from 18 down to 10 at which the widest word fits a cell, 10 when none
  /// does.
  private var fittingSize: CGFloat {
    let cell = (width - Self.spacing * CGFloat(Self.columns - 1)) / CGFloat(Self.columns)
    guard cell > 0 else { return 10 }
    for size in stride(from: CGFloat(18), through: 10, by: -1) {
      let font = NyxFont.uiFont(for: Self.style, size: size * point)
      let widest = words.map { ($0 as NSString).size(withAttributes: [.font: font]).width }.max()
      if (widest ?? 0).rounded(.up) <= cell { return size }
    }
    return 10
  }
}
