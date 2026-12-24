import NyxDomain
import SwiftUI

/// What a contact's row in a picker shows: the values `ContactItem.kt` reads from a `Contact`.
public struct ContactItemModel: Identifiable, Hashable, Sendable {
  /// The contact's id, for the caller: the id of its direct chat, which seeds the generated avatar.
  public var id: String
  /// The contact's name, which the initials of the generated avatar come from.
  public var displayName: String
  /// The picture the contact set, nil for a generated avatar.
  public var picture: AttachmentImageRef?
  public var isSelected: Bool

  public init(
    id: String, displayName: String, picture: AttachmentImageRef? = nil, isSelected: Bool = false
  ) {
    self.id = id
    self.displayName = displayName
    self.picture = picture
    self.isSelected = isSelected
  }
}

/// A contact's row in a picker: the generated avatar and the name; selected, on
/// a tile of white at 0.05 with a white checkmark in a glass ring at the trailing end.
///
/// A tap calls `action`. VoiceOver reads the row as one button, the avatar's initials and the
/// name, and reads a selected row as selected, which Android does not say.
public struct ContactItem: View {
  @Environment(\.nyxTheme) private var theme
  /// The side of the white circle of the checkmark, 12 dp.
  static let checkSize: CGFloat = .ui(12)
  /// The glyph of the checkmark, 8 dp.
  static let checkGlyphSize: CGFloat = .ui(8)

  let contact: ContactItemModel
  let action: () -> Void

  public init(_ contact: ContactItemModel, action: @escaping () -> Void) {
    self.contact = contact
    self.action = action
  }

  public var body: some View {
    // The clickable sits after the background in both states, so its ripple is the row's
    // rectangle.
    Button(action: action) {
      if contact.isSelected {
        selected
      } else {
        unselected
      }
    }
    .buttonStyle(NyxPressStyle())
    .accessibilityAddTraits(contact.isSelected ? .isSelected : [])
  }

  private var selected: some View {
    HStack(spacing: .ui(16)) {
      avatar
      name
        .frame(maxWidth: .infinity, alignment: .leading)
      GlowCheckmark(iconSize: Self.checkGlyphSize, containerSize: Self.checkSize)
    }
    .padding(EdgeInsets(top: .ui(4), leading: .ui(4), bottom: .ui(4), trailing: .ui(16)))
    .frame(maxWidth: .infinity, alignment: .leading)
    .background(
      theme.colors.content.copy(alpha: 0.05),
      in: RoundedRectangle(cornerRadius: .ui(16), style: .circular))
  }

  private var unselected: some View {
    HStack(spacing: .ui(16)) {
      avatar
      name
    }
    .padding(.ui(4))
    .frame(maxWidth: .infinity, alignment: .leading)
  }

  private var avatar: some View {
    AvatarImage(
      name: contact.displayName, seed: contact.id, picture: contact.picture, size: .ui(48))
  }

  private var name: some View {
    Text(contact.displayName)
      .nyxTextStyle(ComponentTextStyles.rowName)
      .foregroundStyle(theme.colors.content)
      .multilineTextAlignment(.leading)
  }
}

#Preview("ContactItem") {
  VStack(spacing: 0) {
    ContactItem(ContactItemModel(id: "1", displayName: "Ana Marić", isSelected: true)) {}
    ContactItem(ContactItemModel(id: "2", displayName: "Bob")) {}
  }
  .padding(NyxDimensions.contentPaddingHorizontal)
  .frame(maxHeight: .infinity, alignment: .top)
  .background(NyxPalette.dark.background)
  .nyxTheme()
}
