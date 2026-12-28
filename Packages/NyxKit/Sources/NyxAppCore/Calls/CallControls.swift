import NyxDesignSystem
import NyxDomain
import NyxL10n
import SwiftUI

/// The 72 point face of a call button: Accept or Decline, or the neutral glass of Hang up on a
/// video call. Accept carries a soft glow and a thin ring 6 points out. The small one, 48 points,
/// is the plain circle.
struct CallCircleFace: View {
  enum Tone {
    case accept
    case decline
    case glass
  }

  @Environment(\.nyxTheme) private var theme
  let icon: NyxIcon
  var rotation: Angle = .zero
  let tone: Tone
  var isSmall = false

  static let side: CGFloat = .ui(72)
  private var diameter: CGFloat { isSmall ? .ui(48) : Self.side }

  var body: some View {
    NyxIconView(icon: icon, size: .ui(isSmall ? 24 : 28))
      .rotationEffect(rotation)
      .foregroundStyle(glyph)
      .frame(width: diameter, height: diameter)
      .background { fill }
      .background {
        if tone == .accept, !isSmall {
          Circle()
            .stroke(theme.colors.onlineGreen.copy(alpha: 0.6).color, lineWidth: 1)
            .padding(-6)
        }
      }
      .contentShape(Circle())
  }

  private var glyph: Color {
    switch tone {
    case .accept: theme.colors.onContent.color
    case .decline: theme.colors.onSolid.color
    case .glass: theme.colors.content.color
    }
  }

  @ViewBuilder private var fill: some View {
    switch tone {
    case .accept:
      Circle().fill(theme.colors.onlineGreen.color)
        .shadow(color: theme.colors.onlineGreen.copy(alpha: 0.5).color, radius: isSmall ? 0 : 20)
    case .decline: Circle().fill(theme.colors.danger.color)
    case .glass: Color.clear.glassFill(in: Circle())
    }
  }
}

struct CallCircleButton: View {
  let label: String
  let icon: NyxIcon
  var rotation: Angle = .zero
  let tone: CallCircleFace.Tone
  var isSmall = false
  let action: () -> Void

  var body: some View {
    Button(action: action) {
      CallCircleFace(icon: icon, rotation: rotation, tone: tone, isSmall: isSmall)
    }
    .buttonStyle(.plain)
    .accessibilityLabel(label)
  }
}

/// What an in-call control shows: a glyph, and a neutral circle behind it while it is on. The
/// control never takes an accent: on or off only changes the glyph and that circle.
enum CallControl: Equatable {
  case mute
  case speaker(CallAudioRoute)
  case camera
  case flip

  func glyph(isOn: Bool) -> NyxIcon {
    switch self {
    case .mute: isOn ? .microphoneOffFilled : .microphone
    case .speaker(.bluetooth): .bluetooth
    case .speaker(.wired): .headphones
    case .speaker: isOn ? .volume2Filled : .volume2
    case .camera: isOn ? .videoFilled : .video
    case .flip: .cameraRotate
    }
  }

  func hasCircle(isOn: Bool) -> Bool {
    isOn && self != .flip
  }
}

/// The 28 point glyph of a control in a 56 point target, over a circle of white at 20% while on.
struct CallControlFace: View {
  @Environment(\.nyxTheme) private var theme
  let control: CallControl
  let isOn: Bool

  var body: some View {
    NyxIconView(icon: control.glyph(isOn: isOn), size: .ui(28))
      .foregroundStyle(theme.colors.content.color)
      .frame(width: .ui(56), height: .ui(56))
      .background {
        if control.hasCircle(isOn: isOn) {
          Circle().fill(theme.colors.content.copy(alpha: 0.2).color)
        }
      }
      .contentShape(Circle())
  }
}

struct CallIconButton: View {
  let label: String
  let control: CallControl
  var isOn = false
  let action: () -> Void

  var body: some View {
    Button(action: action) {
      CallControlFace(control: control, isOn: isOn)
    }
    .buttonStyle(.plain)
    .accessibilityLabel(label)
    .accessibilityAddTraits(isOn ? .isSelected : [])
  }
}

/// The speaker control of every call: a tap moves the sound between the loudspeaker and the
/// earpiece, and with a headset connected it opens the list of routes instead.
struct CallSpeakerControl: View {
  let route: CallAudioRoute
  let externalRoutes: [CallAudioRoute]
  let toggle: () -> Void
  let select: (CallAudioRoute) -> Void

  var body: some View {
    if externalRoutes.isEmpty {
      CallIconButton(
        label: L10n.string(route == .speaker ? .callSpeakerOff : .callSpeakerOn),
        control: .speaker(route), isOn: route == .speaker, action: toggle)
    } else {
      let wired = externalRoutes.contains(.wired)
      CallRouteMenu(
        route: route, routes: (wired ? [] : [.earpiece]) + [.speaker] + externalRoutes,
        select: select)
    }
  }
}

/// The speaker control with a headset connected: a tap opens the list of routes.
struct CallRouteMenu: View {
  let route: CallAudioRoute
  let routes: [CallAudioRoute]
  let select: (CallAudioRoute) -> Void

  var body: some View {
    Menu {
      Picker(
        L10n.string(.callAudioOutput),
        selection: Binding(get: { route }, set: select)
      ) {
        ForEach(routes, id: \.self) { Text(Self.name($0)).tag($0) }
      }
      .pickerStyle(.inline)
    } label: {
      CallControlFace(control: .speaker(route), isOn: route != .earpiece)
    }
    .accessibilityLabel(Self.name(route))
    .accessibilityAddTraits(route != .earpiece ? .isSelected : [])
  }

  private static func name(_ route: CallAudioRoute) -> String {
    switch route {
    case .earpiece: L10n.string(.callRouteEarpiece)
    case .speaker: L10n.string(.callRouteSpeaker)
    case .bluetooth: L10n.string(.callRouteBluetooth)
    case .wired: L10n.string(.callRouteWired)
    }
  }
}

/// The contact's avatar with ripples spreading from its edge while the call rings: three 1 point
/// rings, each growing 72 points out as it fades from 22% to nothing over 2.4 seconds, 0.8
/// seconds apart. They fade out over 300 milliseconds when the ringing ends. Under Reduce Motion
/// three still rings stand while it rings.
struct CallAvatar: View {
  @Environment(\.nyxTheme) private var theme
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  let name: String
  /// The id of the chat the call is in, which colours the generated avatar.
  let seed: String
  let picture: AttachmentImageRef?
  let rings: Bool
  @State private var showsRings: Bool
  @State private var fade = 1.0
  @State private var startedAt = Date.now

  static let size: CGFloat = .ui(96)
  /// How far the outer ring reaches beyond the avatar's edge.
  static let reach: CGFloat = .ui(72)
  private static let period = 2.4
  private static let stagger = 0.8
  private static let ringCount = 3
  private static let stillAlphas: [Double] = [0.18, 0.12, 0.07]

  init(name: String, seed: String, picture: AttachmentImageRef?, rings: Bool) {
    self.name = name
    self.seed = seed
    self.picture = picture
    self.rings = rings
    _showsRings = State(initialValue: rings)
  }

  var body: some View {
    AvatarImage(
      name: name, seed: seed, picture: picture, size: Self.size, cornerRadius: Self.size / 2,
      contentDescription: nil
    )
    .overlay {
      if showsRings {
        Group {
          if reduceMotion {
            stillRings
          } else {
            TimelineView(.animation) { context in
              ripples(at: context.date.timeIntervalSince(startedAt))
            }
          }
        }
        .opacity(fade)
      }
    }
    .task(id: rings) {
      if rings {
        startedAt = .now
        fade = 1
        showsRings = true
      } else {
        withAnimation(.linear(duration: 0.3)) { fade = 0 }
        try? await Task.sleep(for: .milliseconds(300))
        showsRings = false
      }
    }
    .accessibilityHidden(true)
  }

  private var stillRings: some View {
    ForEach(0..<Self.ringCount, id: \.self) { index in
      ring(grown: Self.reach * CGFloat(index + 1) / 3, alpha: Self.stillAlphas[index])
    }
  }

  private func ripples(at elapsed: TimeInterval) -> some View {
    ForEach(0..<Self.ringCount, id: \.self) { index in
      let local = elapsed - Double(index) * Self.stagger
      let progress =
        local < 0 ? 0 : local.truncatingRemainder(dividingBy: Self.period) / Self.period
      ring(grown: Self.reach * progress, alpha: local < 0 ? 0 : 0.22 * (1 - progress))
    }
  }

  private func ring(grown: CGFloat, alpha: Double) -> some View {
    Circle()
      .stroke(theme.colors.content.copy(alpha: Float(alpha)).color, lineWidth: 1)
      .frame(width: Self.size + 2 * grown, height: Self.size + 2 * grown)
  }
}
