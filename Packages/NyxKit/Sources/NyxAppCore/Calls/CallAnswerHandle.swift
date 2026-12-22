import NyxDesignSystem
import NyxL10n
import SwiftUI

/// The incoming call's answer control, on the pattern of Google Phone and WhatsApp: one phone
/// handle to drag up to answer and down to decline, with a hint that bounces until the first
/// touch. Under VoiceOver it is two plain buttons, because swiping is hard with a screen reader.
struct CallAnswerHandle: View {
  enum Zone {
    case rest
    case answer
    case decline
  }

  @Environment(\.nyxTheme) private var theme
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver
  let withVideo: Bool
  let answer: () -> Void
  let answerWithoutVideo: () -> Void
  let decline: () -> Void
  @State private var drag: CGFloat = 0
  @State private var lift: CGFloat = 0
  @State private var touched = false
  @State private var hintStart = Date.now

  static let height: CGFloat = .ui(272)
  private static let threshold: CGFloat = 96
  private static let maxDrag: CGFloat = 120
  /// Under the handle: the 120 points above the safe area, less the controls' 32.
  private static let bottomInset: CGFloat = .ui(88)
  private static let hintPeriod = 1.6
  private static let chevronStep = 0.12

  private var zone: Zone {
    if drag <= -Self.threshold { return .answer }
    if drag >= Self.threshold { return .decline }
    return .rest
  }

  var body: some View {
    GeometryReader { proxy in
      let centre = CGPoint(
        x: proxy.size.width / 2,
        y: proxy.size.height - Self.bottomInset - CallCircleFace.side / 2)
      if voiceOver {
        plainButtons(width: proxy.size.width, y: centre.y)
      } else {
        handle(at: centre)
      }
      if withVideo {
        GlassButton(
          "", size: .medium, icon: .videoOff, isRound: true,
          contentDescription: L10n.string(.callAnswerWithoutVideo), action: answerWithoutVideo
        )
        .position(x: voiceOver ? proxy.size.width / 2 : proxy.size.width / 4, y: centre.y)
      }
    }
    .frame(height: Self.height)
    .sensoryFeedback(.impact(weight: .light), trigger: zone) { _, new in new != .rest }
  }

  private func handle(at centre: CGPoint) -> some View {
    ZStack {
      Capsule()
        .fill(theme.colors.content.copy(alpha: 0.2).color)
        .frame(width: .ui(4), height: Self.threshold)
        .position(x: centre.x, y: centre.y - Self.threshold / 2)
        .opacity(drag < 0 ? 1 : 0)
      if !touched { chevrons.position(x: centre.x, y: centre.y - 80) }
      ZStack {
        CallCircleFace(icon: .phone, tone: .accept)
          .opacity(1 - declineProgress)
        CallCircleFace(icon: .phoneOff, tone: .decline)
          .opacity(declineProgress)
      }
      .position(centre)
      .offset(y: drag - lift)
      .gesture(dragGesture)
      .accessibilityElement()
      .accessibilityAddTraits(.isButton)
      .accessibilityLabel(L10n.string(.callAnswer))
      .accessibilityAction(named: Text(L10n.string(.callAnswer)), answer)
      .accessibilityAction(named: Text(L10n.string(.callDecline)), decline)
      Text(label)
        .nyxTextStyle(NyxTypography.bodyMedium)
        .foregroundStyle(theme.colors.content.copy(alpha: 0.7).color)
        .position(x: centre.x, y: centre.y + CallCircleFace.side / 2 + 22)
        .offset(y: drag)
        .accessibilityHidden(true)
    }
    .task(id: touched || reduceMotion) {
      while !touched && !reduceMotion && !Task.isCancelled {
        withAnimation(.spring(duration: 0.3, bounce: 0.3)) { lift = 16 }
        try? await Task.sleep(for: .milliseconds(200))
        withAnimation(.spring(duration: 0.5, bounce: 0.5)) { lift = 0 }
        try? await Task.sleep(for: .milliseconds(1400))
      }
    }
  }

  /// How far the handle has turned into the decline button: none at rest, all at the threshold.
  private var declineProgress: Double {
    Double(min(1, max(0, drag / Self.threshold)))
  }

  private var label: String {
    L10n.string(drag > 0 ? .callReleaseToDecline : .callSwipeToAnswer)
  }

  private var dragGesture: some Gesture {
    DragGesture(minimumDistance: 0, coordinateSpace: .global)
      .onChanged { value in
        touched = true
        drag = min(Self.maxDrag, max(-Self.maxDrag, value.translation.height))
      }
      .onEnded { _ in
        switch zone {
        case .answer: answer()
        case .decline: decline()
        case .rest: break
        }
        withAnimation(.spring(duration: 0.3, bounce: 0.3)) { drag = 0 }
      }
  }

  private var chevrons: some View {
    TimelineView(.animation(paused: reduceMotion)) { context in
      let phase = context.date.timeIntervalSince(hintStart).truncatingRemainder(
        dividingBy: Self.hintPeriod)
      VStack(spacing: 0) {
        ForEach((0..<3).reversed(), id: \.self) { index in
          NyxIconView(icon: .chevronUp, size: .ui(20))
            .foregroundStyle(theme.colors.content.color)
            .opacity(reduceMotion ? 0.8 : Self.chevronAlpha(index: index, phase: phase))
        }
      }
    }
    .accessibilityHidden(true)
  }

  /// Each chevron fades in and out once per period, the one nearest the handle first and the next
  /// 120 milliseconds after it.
  static func chevronAlpha(index: Int, phase: TimeInterval) -> Double {
    let progress = min(1, max(0, (phase - Double(index) * chevronStep) / 0.48))
    return 0.8 * sin(.pi * progress)
  }

  private func plainButtons(width: CGFloat, y: CGFloat) -> some View {
    let acceptAt: CGFloat = withVideo ? 1.0 / 4 : 1.0 / 3
    return ZStack {
      plainButton(
        L10n.string(.callAnswer), tone: .accept, icon: withVideo ? .video : .phone, action: answer
      )
      .position(x: width * acceptAt, y: y)
      plainButton(L10n.string(.callDecline), tone: .decline, icon: .phoneOff, action: decline)
        .position(x: width * (1 - acceptAt), y: y)
    }
  }

  private func plainButton(
    _ label: String, tone: CallCircleFace.Tone, icon: NyxIcon, action: @escaping () -> Void
  ) -> some View {
    VStack(spacing: .ui(12)) {
      CallCircleButton(label: label, icon: icon, tone: tone, action: action)
      Text(label)
        .nyxTextStyle(NyxTypography.bodyMedium)
        .foregroundStyle(theme.colors.content.color)
        .accessibilityHidden(true)
    }
  }
}
