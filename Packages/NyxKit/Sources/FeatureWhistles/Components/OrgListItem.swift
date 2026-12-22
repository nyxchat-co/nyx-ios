import NyxDesignSystem
import NyxL10n
import SwiftUI

/// One organisation in the directory.
///
/// Takes plain values rather than an `Organization` so previews and tests can build a row without
/// a directory document.
///
/// An organisation that is not accepting whistles is dimmed and labelled, but stays tappable: the
/// detail screen is where "why can I not write to them" gets answered, and hiding the row would
/// read as the organisation having disappeared. The whole card takes the tap, and VoiceOver reads
/// it as one button whose hint is "Open organisation" (Android's `onClickLabel`).
public struct OrgListItem: View {
  /// `DESCRIPTION_MAX_LINES`: enough of the description to tell two organisations apart, without
  /// turning the row into a card.
  static let descriptionMaxLines = 2

  let name: String
  let description: String
  let logoUrl: String?
  let verified: Bool
  let active: Bool
  let responseTimeHint: String?
  let onClick: () -> Void

  @Environment(\.nyxTheme) private var theme

  public init(
    name: String,
    description: String,
    logoUrl: String?,
    verified: Bool,
    active: Bool,
    responseTimeHint: String? = nil,
    onClick: @escaping () -> Void
  ) {
    self.name = name
    self.description = description
    self.logoUrl = logoUrl
    self.verified = verified
    self.active = active
    self.responseTimeHint = responseTimeHint
    self.onClick = onClick
  }

  public var body: some View {
    let onSurface = theme.colorScheme.onSurface
    let shape = WhistleGlassCard.shape
    let lines = Self.lines(
      description: description, responseTimeHint: responseTimeHint, active: active)
    Button(action: onClick) {
      HStack(alignment: .top, spacing: NyxDimensions.listItemSpacing) {
        // Labelled by default ("Logo of <name>"), which does repeat the name the row already
        // reads out. An unlabelled image is the worse of the two.
        OrgLogo(name: name, logoURL: OrgLogo.safeLogoURL(logoUrl), onList: true)

        VStack(alignment: .leading, spacing: NyxDimensions.textGapTight) {
          HStack(spacing: NyxDimensions.spacingXSmall) {
            Text(name)
              .nyxTextStyleInLineBox(NyxTypography.titleMedium)
              .foregroundStyle(onSurface.copy(alpha: Self.contentAlpha(active: active)))
              .lineLimit(1)
              .truncationMode(.tail)
            if verified {
              VerifiedBadge()
            }
          }

          if let description = lines.description {
            Text(description)
              .nyxTextStyleInLineBox(NyxTypography.bodyMedium)
              .foregroundStyle(onSurface.copy(alpha: WhistleDefaults.supportingAlpha))
              .lineLimit(Self.descriptionMaxLines)
              .truncationMode(.tail)
          }

          if let hint = lines.responseTimeHint {
            Text(hint)
              .nyxTextStyleInLineBox(NyxTypography.bodySmall)
              .foregroundStyle(onSurface.copy(alpha: WhistleDefaults.supportingAlpha))
              .lineLimit(1)
              .truncationMode(.tail)
          }

          if lines.showsInactive {
            Text(L10n.string(.whistlesOrgInactive))
              .nyxTextStyleInLineBox(NyxTypography.bodySmall)
              .foregroundStyle(onSurface.copy(alpha: WhistleDefaults.secondaryAlpha))
          }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
      }
      .padding(NyxDimensions.paddingMedium)
      .frame(maxWidth: .infinity, minHeight: NyxDimensions.minTouchTarget, alignment: .topLeading)
      .whistleGlassCard()
      .contentShape(shape)
    }
    .buttonStyle(NyxPressStyle(shape: AnyShape(shape)))
    .accessibilityElement(children: .combine)
    .accessibilityHint(L10n.string(.contentDescWhistleOpenOrg))
  }

  /// The name's alpha: full for an organisation taking whistles, `inactiveAlpha` otherwise.
  static func contentAlpha(active: Bool) -> Float {
    active ? WhistleDefaults.labelAlpha : WhistleDefaults.inactiveAlpha
  }

  /// Which of the lines under the name the row draws: the description and the response-time
  /// hint unless blank, and the inactive label for an organisation not taking whistles.
  struct Lines: Hashable {
    let description: String?
    let responseTimeHint: String?
    let showsInactive: Bool
  }

  static func lines(description: String, responseTimeHint: String?, active: Bool) -> Lines {
    Lines(
      description: WhistleText.nonBlank(description),
      responseTimeHint: responseTimeHint.flatMap(WhistleText.nonBlank),
      showsInactive: !active
    )
  }
}

/// The tick beside a verified organisation's name.
///
/// Carries its own label because it is the only thing that says "verified" — the word itself is
/// not drawn on a directory row.
public struct VerifiedBadge: View {
  @Environment(\.nyxTheme) private var theme

  public init() {}

  public var body: some View {
    NyxIconView(
      icon: .rosetteDiscountCheck,
      size: NyxDimensions.orgVerifiedBadgeSize,
      label: L10n.string(.contentDescVerifiedBadge)
    )
    .foregroundStyle(theme.colors.content)
  }
}

#Preview("OrgListItem") {
  VStack(spacing: NyxDimensions.spacingSmall) {
    OrgListItem(
      name: "Demo News",
      description: "An investigative desk covering public procurement.",
      logoUrl: nil,
      verified: true,
      active: true,
      responseTimeHint: "Usually replies within 2 days"
    ) {}
    OrgListItem(
      name: "Northern Labour Bureau",
      description: "Workplace safety reporting.",
      logoUrl: nil,
      verified: false,
      active: false
    ) {}
  }
  .padding(NyxDimensions.contentPaddingHorizontal)
  .frame(maxWidth: .infinity, maxHeight: .infinity)
  .background(NyxPalette.dark.background)
  .nyxTheme()
}
