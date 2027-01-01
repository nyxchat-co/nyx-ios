import NyxDomain
import NyxL10n
import SwiftUI

/// A message the message search found on the Chats tab: the
/// conversation's avatar, 48 points with 16 point corners; its name on one line beside the time
/// the message was sent; and under them, on at most two lines, the part of the message around the
/// match (`MessageSearchResult.getMatchSnippet`), the match marked by `SearchHighlight` and the rest at white
/// 0.5, after who sent it: the sender's name for a group message from someone else, "You: " for
/// a message of ours (`search_result_you_prefix`), at white 0.7.
///
/// The whole row takes a tap, which hands the result back.
public struct MessageSearchResultItem: View {
  @Environment(\.nyxTheme) private var theme
  /// The avatar's side, 48 dp.
  static let avatarSize: CGFloat = .ui(48)
  /// The avatar's corners, 16 dp.
  static let avatarCornerRadius: CGFloat = .ui(16)
  /// White at 0.5: the time, and the snippet around its match.
  static let mutedAlpha: Float = 0.5
  /// White at 0.7: who sent the message.
  static let senderAlpha: Float = 0.7

  let result: MessageSearchResult
  let searchQuery: String
  let onClick: (MessageSearchResult) -> Void

  public init(
    result: MessageSearchResult,
    searchQuery: String,
    onClick: @escaping (MessageSearchResult) -> Void
  ) {
    self.result = result
    self.searchQuery = searchQuery
    self.onClick = onClick
  }

  public var body: some View {
    // The press layer covers the whole padded row, where Android's `clickable` sits.
    Button {
      onClick(result)
    } label: {
      HStack(alignment: .top, spacing: .ui(12)) {
        if result.conversationType == .noteToSelf {
          NoteToSelfAvatar(size: Self.avatarSize, cornerRadius: Self.avatarCornerRadius)
        } else {
          AvatarImage(
            name: result.conversationName,
            seed: result.conversationId,
            imageURL: result.conversationAvatarUrl.flatMap(URL.init(string:)),
            picture: result.conversationPicture,
            size: Self.avatarSize,
            cornerRadius: Self.avatarCornerRadius
          )
        }
        VStack(alignment: .leading, spacing: NyxDimensions.textGapTight) {
          HStack(spacing: 0) {
            // The note has no name of its own: the row says it in the user's language
            Text(
              result.conversationType == .noteToSelf
                ? L10n.string(.noteToSelfTitle) : result.conversationName
            )
            .nyxTextStyleInLineBox(ComponentTextStyles.messageSearchName)
            .foregroundStyle(theme.colors.content)
            .lineLimit(1)
            .truncationMode(.tail)
            .frame(maxWidth: .infinity, alignment: .leading)
            Text(Self.timestampText(result.timestamp))
              .nyxTextStyleInLineBox(ComponentTextStyles.messageSearchTime)
              .foregroundStyle(theme.colors.content.copy(alpha: Self.mutedAlpha))
              // Compose measures it before the weighted name, so it keeps its width.
              .layoutPriority(1)
          }
          Text(snippetText)
            .nyxTextStyleInLineBox(ComponentTextStyles.messageSearchSnippet)
            .lineLimit(2)
            .truncationMode(.tail)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
      }
      .padding(.horizontal, .ui(20))
      .padding(.vertical, .ui(12))
      .frame(maxWidth: .infinity)
    }
    .buttonStyle(NyxPressStyle())
  }

  /// The snippet line with its colours and the bold face of the match.
  private var snippetText: AttributedString {
    let style = ComponentTextStyles.messageSearchSnippet
    let markFont = SearchHighlight.font(for: style)
    let runs = Self.snippetRuns(
      result, searchQuery: searchQuery, youPrefix: L10n.string(.searchResultYouPrefix))
    return runs.reduce(into: AttributedString()) { text, run in
      var piece = AttributedString(run.text)
      switch run.kind {
      case .sender:
        piece.foregroundColor = theme.colors.content.copy(alpha: Self.senderAlpha).color
      case .context:
        piece.foregroundColor = theme.colors.content.copy(alpha: Self.mutedAlpha).color
      case .match:
        piece.mergeAttributes(
          SearchHighlight.attributes(content: theme.colors.content, font: markFont))
      }
      text += piece
    }
  }

  /// A piece of the snippet line.
  struct SnippetRun: Equatable {
    enum Kind: Equatable {
      /// Who sent the message.
      case sender
      /// The message around its match.
      case context
      case match
    }

    let text: String
    let kind: Kind
  }

  /// The snippet line of `result` for `searchQuery`, as Android builds its two annotated strings:
  /// for a group message from someone else, the sender's name and `": "`, written as Android
  /// writes it; else, for a message of ours, `youPrefix` when it is not empty; then the message
  /// before the match, the match when there is one, and the message after it. The snippet is
  /// `getMatchSnippet` of the query as typed.
  static func snippetRuns(
    _ result: MessageSearchResult,
    searchQuery: String,
    youPrefix: String
  ) -> [SnippetRun] {
    let snippet = result.getMatchSnippet(searchQuery)
    var runs: [SnippetRun] = []
    if result.isGroupMessage && !result.isFromCurrentUser {
      runs.append(SnippetRun(text: "\(result.senderName): ", kind: .sender))
    } else if result.isFromCurrentUser && !youPrefix.isEmpty {
      runs.append(SnippetRun(text: youPrefix, kind: .sender))
    }
    runs.append(SnippetRun(text: snippet.beforeMatch, kind: .context))
    if snippet.hasMatch {
      runs.append(SnippetRun(text: snippet.matchText, kind: .match))
    }
    runs.append(SnippetRun(text: snippet.afterMatch, kind: .context))
    return runs
  }

  /// When the message was sent, as the result shows it (`formatSearchResultTimestamp`): hours and
  /// minutes on a 24 hour clock today, the short weekday this week, the day and month this year,
  /// and with the year before, in the order and punctuation of `locale`, in `timeZone`.
  ///
  /// The day and the week are `now`'s in the Gregorian calendar of `locale`, which picks the
  /// first day of the week and how many days the first week of a year needs, as `java.util.Calendar`
  /// does; a day of this week in another year is not this week, as Android compares the year and
  /// the week of the year.
  static func timestampText(
    _ timestamp: Int64,
    now: Date = Date(),
    locale: Locale = L10n.locale,
    timeZone: TimeZone = .current
  ) -> String {
    var calendar = Calendar(identifier: .gregorian)
    calendar.locale = locale
    calendar.timeZone = timeZone
    let date = Date(timeIntervalSince1970: Double(timestamp) / 1000)

    let isThisYear = calendar.component(.year, from: date) == calendar.component(.year, from: now)
    let isToday =
      isThisYear
      && calendar.ordinality(of: .day, in: .year, for: date)
        == calendar.ordinality(of: .day, in: .year, for: now)
    let isThisWeek =
      isThisYear
      && calendar.component(.weekOfYear, from: date) == calendar.component(.weekOfYear, from: now)

    let formatter = DateFormatter()
    formatter.calendar = calendar
    formatter.locale = locale
    formatter.timeZone = timeZone
    if isToday {
      formatter.dateFormat = "HH:mm"
    } else if isThisWeek {
      formatter.dateFormat = "EEE"
    } else {
      formatter.setLocalizedDateFormatFromTemplate(isThisYear ? "dMMM" : "dMMMy")
    }
    return formatter.string(from: date)
  }
}

#Preview("MessageSearchResultItem") {
  let now = Int64(Date().timeIntervalSince1970 * 1000)
  VStack(spacing: 0) {
    MessageSearchResultItem(
      result: MessageSearchResult(
        messageId: "m-1", conversationId: "c-1", conversationName: "Ana Marić",
        conversationAvatarUrl: nil, conversationType: .direct, senderName: "Ana Marić",
        senderId: "s-1", messageContent: "See you at the station at nine", timestamp: now,
        isFromCurrentUser: false),
      searchQuery: "station"
    ) { _ in }
    MessageSearchResultItem(
      result: MessageSearchResult(
        messageId: "m-2", conversationId: "c-2", conversationName: "Book club",
        conversationAvatarUrl: nil, conversationType: .group, senderName: "Marko",
        senderId: "s-2", messageContent: "The station scene was the best part",
        timestamp: now - 3 * 86_400_000, isFromCurrentUser: false),
      searchQuery: "station"
    ) { _ in }
    MessageSearchResultItem(
      result: MessageSearchResult(
        messageId: "m-3", conversationId: "c-1", conversationName: "Ana Marić",
        conversationAvatarUrl: nil, conversationType: .direct, senderName: "Me",
        senderId: "s-3", messageContent: "Which station?", timestamp: now - 90 * 86_400_000,
        isFromCurrentUser: true),
      searchQuery: "station"
    ) { _ in }
  }
  .frame(maxHeight: .infinity, alignment: .top)
  .background(NyxPalette.dark.background)
  .nyxTheme()
}
