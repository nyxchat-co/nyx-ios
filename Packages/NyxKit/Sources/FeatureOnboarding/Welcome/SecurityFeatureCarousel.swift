import NyxDesignSystem
import NyxL10n
import SwiftUI

/// One mock message of the welcome carousel.
struct SecurityFeature: Hashable {
  let username: String
  let message: String
  let time: String
}

/// The welcome carousel's endless loop: one item further on every step, as nyx-android's
/// `SecurityFeatureCarousel` scrolls a list as long as an `Int` allows.
///
/// The view draws one turn of the ten features and the rows that show below its last one; once a
/// whole turn has scrolled, the offset goes back by a turn, which shows the same rows.
enum CarouselAutoScroll {
  /// The features in one turn of the loop.
  static let itemCount = 10
  /// The height of an item, 64 points times the UI scale.
  static let itemHeight: CGFloat = .ui(64)
  /// The space between items, 12 points times the UI scale.
  static let itemSpacing: CGFloat = .ui(12)
  /// How far one step scrolls: an item and the space after it.
  static let pitch = itemHeight + itemSpacing
  /// The fewest items the carousel shows, so a short screen still shows a list.
  static let minVisibleItems = 3
  /// How long the carousel rests on an item, 2000 ms.
  static let dwell: Duration = .milliseconds(2000)

  /// The carousel's height for the room it is given: as many whole items as fit, at least
  /// `minVisibleItems`, so no item is cut by the edge.
  static func fittedHeight(for room: CGFloat) -> CGFloat {
    let fits = Int(((room + itemSpacing) / pitch).rounded(.down))
    let count = min(max(fits, minVisibleItems), itemCount)
    return CGFloat(count) * pitch - itemSpacing
  }

  /// The rows to draw for a carousel of `height`: one turn, and the rows that show below its last
  /// item at the end of the turn and one step past it.
  static func rowCount(height: CGFloat) -> Int {
    itemCount + Int((height / pitch).rounded(.up)) + 1
  }

  /// `offset` brought back into the first turn, where the same rows show.
  static func wrapped(_ offset: CGFloat) -> CGFloat {
    let turn = CGFloat(itemCount) * pitch
    return offset >= turn ? offset - turn : offset
  }
}

/// The welcome screen's carousel of mock encrypted messages, scrolling by itself.
///
/// It takes no touches. A gradient of the background fades it out at the top and the bottom.
/// VoiceOver reads it as one sentence describing what it depicts, as Android's
/// `clearAndSetSemantics` does, instead of rows of asterisks.
struct SecurityFeatureCarousel: View {
  @Environment(\.nyxTheme) private var theme
  /// Compose's default `spring()`, which `animateScrollToItem` scrolls with: no bounce, stiffness
  /// `Spring.StiffnessMedium` (1500).
  static let scrollSpring = Spring(mass: 1, stiffness: 1500, damping: 2 * 1500.squareRoot())

  var features: [SecurityFeature] = Self.defaultFeatures()

  @State private var offset: CGFloat = 0

  /// The features repeated to `count` rows.
  func rows(_ count: Int) -> [SecurityFeature] {
    (0..<count).map { features[$0 % features.count] }
  }

  var body: some View {
    GeometryReader { room in
      // The action bar's top gap counts as room too: the bottom fade already ends in the
      // background there, so a carousel reaching into it still stops short of the button.
      carousel(
        height: CarouselAutoScroll.fittedHeight(for: room.size.height + NyxDimensions.sectionGap))
    }
    .frame(
      minHeight: CarouselAutoScroll.fittedHeight(for: 0), maxHeight: .infinity, alignment: .top
    )
    .frame(maxWidth: .infinity)
    .allowsHitTesting(false)
    .accessibilityElement(children: .ignore)
    .accessibilityLabel(L10n.string(.welcomeCarouselDescription))
  }

  /// The fade at the top and at the bottom, 48 points each, so every item between them shows
  /// in full however tall the carousel is.
  static let fadeHeight: CGFloat = .ui(48)

  private func carousel(height: CGFloat) -> some View {
    let fade = min(Self.fadeHeight / height, 0.5)
    return ZStack(alignment: .top) {
      VStack(spacing: CarouselAutoScroll.itemSpacing) {
        ForEach(Array(rows(CarouselAutoScroll.rowCount(height: height)).enumerated()), id: \.offset)
        {
          _, feature in
          SecurityFeatureItem(feature: feature)
            .frame(height: CarouselAutoScroll.itemHeight)
        }
      }
      .offset(y: -offset)
      // minHeight 0: a frame with only a maximum takes the list's full height, and then nothing is
      // clipped and the list spills over the header.
      .frame(maxWidth: .infinity, minHeight: 0, maxHeight: .infinity, alignment: .top)
      .clipped()

      LinearGradient(
        stops: [
          .init(color: theme.colors.background.color, location: 0),
          .init(color: theme.colors.background.copy(alpha: 0).color, location: fade),
          .init(color: theme.colors.background.copy(alpha: 0).color, location: 1 - fade),
          .init(color: theme.colors.background.color, location: 1),
        ],
        startPoint: .top,
        endPoint: .bottom
      )
    }
    .frame(height: height)
    .task(id: height) {
      guard !features.isEmpty else { return }
      offset = 0
      while !Task.isCancelled {
        do {
          try await Task.sleep(for: CarouselAutoScroll.dwell)
          withAnimation(.spring(Self.scrollSpring)) { offset += CarouselAutoScroll.pitch }
          try await Task.sleep(for: .seconds(Self.scrollSpring.settlingDuration))
          var jump = Transaction()
          jump.disablesAnimations = true
          withTransaction(jump) { offset = CarouselAutoScroll.wrapped(offset) }
        } catch {
          return
        }
      }
    }
  }

  /// The ten mock messages. The names are strings; the asterisks stand in for ciphertext and the
  /// times are fixed, as in nyx-android's `defaultSecurityFeatures()`.
  static func defaultFeatures() -> [SecurityFeature] {
    [
      SecurityFeature(
        username: L10n.string(.securityUsernameNewsdesk),
        message: "******** *** ******** *********",
        time: "19:45"
      ),
      SecurityFeature(
        username: L10n.string(.securityUsernameDetective),
        message: "******* *** ** ** * ***** ***",
        time: "11:52"
      ),
      SecurityFeature(
        username: L10n.string(.securityUsernamePatriot),
        message: "*** ** ** ***",
        time: "09:49"
      ),
      SecurityFeature(
        username: L10n.string(.securityUsernameTips),
        message: "******** **** ******* **",
        time: "08:32"
      ),
      SecurityFeature(
        username: L10n.string(.securityUsernameDeepthroat),
        message: "*** ******** ** ****",
        time: "15:18"
      ),
      SecurityFeature(
        username: L10n.string(.securityUsernameSupport),
        message: "******* ********** ****",
        time: "14:22"
      ),
      SecurityFeature(
        username: L10n.string(.securityUsernameInvestigative),
        message: "** *** ******* *********",
        time: "12:33"
      ),
      SecurityFeature(
        username: L10n.string(.securityUsernameSeeker),
        message: "******** ** *** *****",
        time: "10:17"
      ),
      SecurityFeature(
        username: L10n.string(.securityUsernameFilmmaker),
        message: "*** *** ******* ****",
        time: "16:41"
      ),
      SecurityFeature(
        username: L10n.string(.securityUsernameInsider),
        message: "******* *** ********",
        time: "07:28"
      ),
    ]
  }
}

/// One row of the carousel: the avatar, the name over the message, and the time.
struct SecurityFeatureItem: View {
  @Environment(\.nyxTheme) private var theme
  /// The avatar's side, 56 points.
  static let avatarSize: CGFloat = .ui(56)
  static let usernameStyle = NyxTypography.ambient.merging(
    fontFamily: .bricolageGrotesque, fontWeight: .normal, fontSize: .ui(16),
    letterSpacing: .ui(-0.8))
  static let messageStyle = NyxTypography.ambient.merging(
    fontFamily: .systemDefault, fontWeight: .light, fontSize: .ui(14))
  static let timeStyle = NyxTypography.ambient.merging(
    fontFamily: .systemDefault, fontWeight: .light, fontSize: .ui(12))

  let feature: SecurityFeature

  var body: some View {
    HStack(spacing: .ui(16)) {
      AnonymousAvatar()
        .frame(width: Self.avatarSize, height: Self.avatarSize)

      VStack(alignment: .leading, spacing: 0) {
        Text(feature.username)
          .nyxTextStyle(Self.usernameStyle)
          .foregroundStyle(theme.colors.contentSecondary)
          .lineLimit(1)
        // One line, cut at the last word that fits, as a Compose `Text` with `maxLines = 1` and
        // the default clip shows it.
        Text(" ")
          .nyxTextStyle(Self.messageStyle)
          .hidden()
          .frame(maxWidth: .infinity, alignment: .leading)
          .overlay(alignment: .topLeading) {
            Text(feature.message)
              .nyxTextStyle(Self.messageStyle)
              .foregroundStyle(theme.colors.contentHint)
              .fixedSize(horizontal: false, vertical: true)
          }
          .clipped()
      }
      .frame(maxWidth: .infinity, alignment: .leading)

      Text(feature.time)
        .nyxTextStyle(Self.timeStyle)
        .foregroundStyle(theme.colors.contentHint)
    }
    .padding(.vertical, .ui(8))
    .frame(maxWidth: .infinity)
  }
}

#Preview("SecurityFeatureCarousel") {
  SecurityFeatureCarousel()
    .padding(.ui(20))
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .background(NyxPalette.dark.background)
    .nyxTheme()
}
