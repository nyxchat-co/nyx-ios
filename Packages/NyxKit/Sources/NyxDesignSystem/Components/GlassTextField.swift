import SwiftUI

/// What every text surface of the app shares: the fill, the rim, the corner radius and the text
/// of a field. `GlassTextField` is the one component that takes input; the chat composer and the
/// PIN dots keep their own structure and take these tokens.
public enum GlassFieldStyle {
  public static let fillAlpha: Float = 0.08
  public static let borderAlpha: Float = 0.15
  public static let borderWidth: CGFloat = 0.5
  public static let errorBorderWidth: CGFloat = 1
  public static let cornerRadius: CGFloat = .ui(12)
  /// The chat composer's field: Android's `GlassFieldShape`, 24 dp.
  public static let composerCornerRadius: CGFloat = .ui(24)
  public static let horizontalPadding: CGFloat = .ui(16)
  public static let verticalPadding: CGFloat = .ui(14)
  /// The text of a field and of its placeholder.
  public static let textStyle = ComponentTextStyles.createGroupField

  public static var shape: RoundedRectangle {
    RoundedRectangle(cornerRadius: cornerRadius, style: .circular)
  }
}

private struct GlassFieldSurface: ViewModifier {
  @Environment(\.nyxTheme) private var theme
  let isError: Bool

  func body(content: Content) -> some View {
    content
      .background(
        theme.colors.content.copy(alpha: GlassFieldStyle.fillAlpha), in: GlassFieldStyle.shape
      )
      .overlay {
        GlassFieldStyle.shape.strokeBorder(
          isError
            ? theme.colors.errorText
            : theme.colors.content.copy(alpha: GlassFieldStyle.borderAlpha),
          lineWidth: isError ? GlassFieldStyle.errorBorderWidth : GlassFieldStyle.borderWidth)
      }
  }
}

extension View {
  /// The fill and the rim of a text field, as `GlassTextField` draws them, for a surface that
  /// holds text but is not a `GlassTextField` (the PIN dots).
  public func glassFieldSurface(isError: Bool = false) -> some View {
    modifier(GlassFieldSurface(isError: isError))
  }
}

/// The text field of the app: text on a faint glass fill with a hairline rim. Every input of a
/// form is this one component.
///
/// A vertical `axis` lets the text grow to `lineLimit` lines, from at least `minHeight` points of
/// text; `showsSearchIcon` puts the magnifying glass before the text; `isSecure` masks it.
/// `error` replaces `helper` under the field, outlines the field in the error colour and is spoken
/// as it appears; `isError` alone outlines the field, for one message that covers several. The placeholder names the field for VoiceOver unless `label` does.
public struct GlassTextField: View {
  @Environment(\.nyxTheme) private var theme
  @FocusState private var ownFocus: Bool

  let placeholder: String
  let text: Binding<String>
  let label: String?
  let helper: String?
  let error: String?
  let isError: Bool
  let axis: Axis
  let lineLimit: Int
  let minHeight: CGFloat?
  let showsSearchIcon: Bool
  let isSecure: Bool
  let keyboardType: UIKeyboardType
  let contentType: UITextContentType?
  let capitalization: TextInputAutocapitalization
  let autocorrects: Bool
  let blocksKeyboards: Bool
  let submitLabel: SubmitLabel
  let onSubmit: (() -> Void)?
  let focus: FocusState<Bool>.Binding?
  let focusIndex: (FocusState<Int?>.Binding, Int)?
  let identifier: String?

  public init(
    placeholder: String,
    text: Binding<String>,
    label: String? = nil,
    helper: String? = nil,
    error: String? = nil,
    isError: Bool = false,
    axis: Axis = .horizontal,
    lineLimit: Int = 1,
    minHeight: CGFloat? = nil,
    showsSearchIcon: Bool = false,
    isSecure: Bool = false,
    keyboardType: UIKeyboardType = .default,
    contentType: UITextContentType? = nil,
    capitalization: TextInputAutocapitalization = .sentences,
    autocorrects: Bool = true,
    blocksKeyboards: Bool = false,
    submitLabel: SubmitLabel = .done,
    onSubmit: (() -> Void)? = nil,
    focus: FocusState<Bool>.Binding? = nil,
    focusIndex: (FocusState<Int?>.Binding, Int)? = nil,
    identifier: String? = nil
  ) {
    self.placeholder = placeholder
    self.text = text
    self.label = label
    self.helper = helper
    self.error = error
    self.isError = isError
    self.axis = axis
    self.lineLimit = lineLimit
    self.minHeight = minHeight
    self.showsSearchIcon = showsSearchIcon
    self.isSecure = isSecure
    self.keyboardType = keyboardType
    self.contentType = contentType
    self.capitalization = capitalization
    self.autocorrects = autocorrects
    self.blocksKeyboards = blocksKeyboards
    self.submitLabel = submitLabel
    self.onSubmit = onSubmit
    self.focus = focus
    self.focusIndex = focusIndex
    self.identifier = identifier
  }

  public var body: some View {
    VStack(alignment: .leading, spacing: NyxDimensions.spacingXSmall) {
      HStack(alignment: .top, spacing: .ui(10)) {
        if showsSearchIcon {
          NyxIconView(icon: .search, size: NyxDimensions.iconSizeSmall)
            .foregroundStyle(theme.colors.content)
            .frame(minHeight: GlassFieldStyle.textStyle.lineHeight)
        }
        input
      }
      .padding(.horizontal, GlassFieldStyle.horizontalPadding)
      .padding(.vertical, GlassFieldStyle.verticalPadding)
      .frame(maxWidth: .infinity, alignment: .leading)
      .glassFieldSurface(isError: error != nil || isError)

      if let error {
        Text(error)
          .nyxTextStyle(NyxTypography.bodySmall)
          .foregroundStyle(theme.colors.errorText)
          .frame(maxWidth: .infinity, alignment: .leading)
          .liveRegion(error, .assertive)
      } else if let helper {
        Text(helper)
          .nyxTextStyle(NyxTypography.bodySmall)
          .foregroundStyle(theme.colors.contentSecondary)
          .frame(maxWidth: .infinity, alignment: .leading)
      }
    }
  }

  private var input: some View {
    field
      .nyxTextStyle(GlassFieldStyle.textStyle)
      .foregroundStyle(theme.colors.content)
      .tint(theme.colors.content.color)
      .keyboardType(keyboardType)
      .textContentType(contentType)
      .textInputAutocapitalization(capitalization)
      .autocorrectionDisabled(!autocorrects)
      .blocksThirdPartyKeyboards(blocksKeyboards)
      .submitLabel(submitLabel)
      .onSubmit {
        (focus ?? $ownFocus).wrappedValue = false
        onSubmit?()
      }
      .modifier(FieldFocus(external: focus, index: focusIndex, own: $ownFocus))
      .accessibilityLabel(label ?? placeholder)
      .modifier(FieldIdentifier(identifier: identifier))
      .frame(maxWidth: .infinity, minHeight: minHeight, alignment: .topLeading)
  }

  @ViewBuilder private var field: some View {
    let prompt = Text(placeholder).foregroundStyle(theme.colors.contentSecondary)
    if isSecure {
      SecureField("", text: text, prompt: prompt)
    } else {
      TextField("", text: text, prompt: prompt, axis: axis)
        .lineLimit(1...max(lineLimit, 1))
    }
  }
}

private struct FieldFocus: ViewModifier {
  let external: FocusState<Bool>.Binding?
  let index: (FocusState<Int?>.Binding, Int)?
  let own: FocusState<Bool>.Binding

  @ViewBuilder func body(content: Content) -> some View {
    if let external {
      content.focused(external)
    } else if let index {
      content.focused(index.0, equals: index.1)
    } else {
      content.focused(own)
    }
  }
}

private struct FieldIdentifier: ViewModifier {
  let identifier: String?

  @ViewBuilder func body(content: Content) -> some View {
    if let identifier {
      content.accessibilityIdentifier(identifier)
    } else {
      content
    }
  }
}
