import NyxDomain
import NyxL10n
import SwiftUI

/// A person the people search found on the Chats tab: their avatar, 48
/// points with 16 point corners and labelled with their name, and their name with each match of
/// the query marked by `SearchHighlight`.
///
/// The whole row takes a tap, which hands the contact back.
public struct PeopleSearchResult: View {
  @Environment(\.nyxTheme) private var theme
  /// The avatar's side, 48 dp.
  static let avatarSize: CGFloat = .ui(48)
  /// The avatar's corners, 16 dp.
  static let avatarCornerRadius: CGFloat = .ui(16)

  let contact: RecentContact
  let searchQuery: String
  let onContactClick: (RecentContact) -> Void

  public init(
    contact: RecentContact,
    searchQuery: String,
    onContactClick: @escaping (RecentContact) -> Void
  ) {
    self.contact = contact
    self.searchQuery = searchQuery
    self.onContactClick = onContactClick
  }

  public var body: some View {
    // The press layer covers the whole row, where Android's `clickable` sits.
    Button {
      onContactClick(contact)
    } label: {
      HStack(spacing: .ui(16)) {
        AvatarImage(
          name: contact.displayName,
          seed: contact.conversationId,
          imageURL: contact.avatarUrl.flatMap(URL.init(string:)),
          picture: contact.picture,
          size: Self.avatarSize,
          cornerRadius: Self.avatarCornerRadius,
          contentDescription: contact.displayName
        )
        Text(
          Self.highlightedName(
            contact.displayName, searchQuery: searchQuery, in: theme.colors,
            markFont: SearchHighlight.font(
              for: ComponentTextStyles.peopleSearchName))
        )
        .nyxTextStyleInLineBox(ComponentTextStyles.peopleSearchName)
        .frame(maxWidth: .infinity, alignment: .leading)
      }
      .frame(maxWidth: .infinity)
    }
    .buttonStyle(NyxPressStyle())
  }

  /// The name in `palette`'s `content`, each match of the query marked by `SearchHighlight`.
  static func highlightedName(
    _ name: String, searchQuery: String, in palette: NyxPalette, markFont: Font
  ) -> AttributedString {
    var text = AttributedString(name)
    text.foregroundColor = palette.content.color
    SearchHighlight.mark(
      &text, of: name, ranges: SearchText.matchRanges(name, query: searchQuery),
      content: palette.content, font: markFont)
    return text
  }
}

#Preview("PeopleSearchResult") {
  VStack(spacing: .ui(30)) {
    PeopleSearchResult(
      contact: RecentContact(
        userId: "1", conversationId: "chat-1", displayName: "Ana Marić", avatarUrl: nil,
        lastContactedAt: 0),
      searchQuery: "mar"
    ) { _ in }
    PeopleSearchResult(
      contact: RecentContact(
        userId: "2", conversationId: "chat-2", displayName: "Marko Petrović", avatarUrl: nil,
        lastContactedAt: 0),
      searchQuery: "mar"
    ) { _ in }
  }
  .padding(.horizontal, .ui(20))
  .frame(maxWidth: .infinity, maxHeight: .infinity)
  .background(NyxPalette.dark.background)
  .nyxTheme()
}
