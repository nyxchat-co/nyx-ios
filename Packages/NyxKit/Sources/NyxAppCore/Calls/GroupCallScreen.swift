import AVFoundation
import NyxDesignSystem
import NyxDomain
import NyxGroupCall
import NyxL10n
import Observation
import SwiftUI

/// What the group call screen shows and does, over `GroupCallsFacade`.
@MainActor
@Observable
public final class GroupCallScreenModel {
  public private(set) var state = GroupCallState()
  public private(set) var isVisible = false
  /// While the app is locked the screen names neither the group nor anyone in it; the call goes on.
  private(set) var isLocked = false
  /// The group's name, the screen's title; nil while the app is locked.
  private(set) var title: String?
  /// When the call connected, for the time in the header; nil before.
  private(set) var connectedAt: Date?
  private(set) var route = CallAudioRoute.speaker
  private(set) var externalRoutes: [CallAudioRoute] = []
  private let calls: any GroupCallsFacade
  private let groupName: @Sendable (String) async -> String?
  private let memberSeeds: @Sendable (String) async -> [String: String]
  /// The avatar seed of each member of the call's group, by group DID, read for the call and again
  /// when a participant turns up whose DID it did not hold.
  private var seeds: [String: String] = [:]
  private var seedsFor: String?
  /// DIDs the last read did not know, so a member who is not in the group's table is not asked for again and again.
  private var unknownDids: Set<String> = []
  private let locked: AsyncStream<Bool>
  private let onNeedsSubscription: @MainActor () -> Void
  private var hideTask: Task<Void, Never>?
  private var titleFor: String?
  private var connectedFor: String?

  public init(
    calls: any GroupCallsFacade,
    groupName: @escaping @Sendable (String) async -> String? = { _ in nil },
    memberSeeds: @escaping @Sendable (String) async -> [String: String] = { _ in [:] },
    locked: AsyncStream<Bool> = AsyncStream { $0.finish() },
    onNeedsSubscription: @escaping @MainActor () -> Void
  ) {
    self.calls = calls
    self.groupName = groupName
    self.memberSeeds = memberSeeds
    self.locked = locked
    self.onNeedsSubscription = onNeedsSubscription
  }

  public func observe() async {
    async let locks: Void = observeLocks()
    for await next in calls.observeState() {
      state = next
      follow(next)
      hideTask?.cancel()
      switch next.phase {
      case .idle:
        isVisible = false
      case .joining, .active, .reconnecting:
        isVisible = true
      case .ended:
        isVisible = true
        if next.failure == .needsSubscription { onNeedsSubscription() }
        hideTask = Task { [weak self] in
          try? await Task.sleep(for: Self.endedShown)
          if !Task.isCancelled { self?.isVisible = false }
        }
      }
    }
    await locks
  }

  private func observeLocks() async {
    for await locked in locked {
      isLocked = locked
      loadTitle(of: state.groupId, participants: state.participants)
    }
  }

  /// Keeps the title and the connect time of the call `next` is about.
  private func follow(_ next: GroupCallState) {
    if next.phase == .active, connectedFor != next.callId {
      connectedFor = next.callId
      connectedAt = .now
    } else if next.phase == .idle {
      connectedFor = nil
      connectedAt = nil
      seeds = [:]
      seedsFor = nil
      unknownDids = []
    }
    loadTitle(of: next.groupId, participants: next.participants)
  }

  /// What colours the tile of `participant`: the seed of the member they are, else their DID. Our
  /// own tile takes the seed every linked device shares.
  func seed(of participant: GroupCallParticipant) -> String {
    if participant.pid == GroupCallScreenModel.ownPid { return AvatarGradient.ownSeed }
    return seeds[participant.memberDid] ?? participant.memberDid
  }

  private func loadSeeds(of groupId: String, participants: [GroupCallParticipant]) {
    guard !isLocked, !groupId.isEmpty else { return }
    let missing = participants.map(\.memberDid).filter {
      !$0.isEmpty && seeds[$0] == nil && !unknownDids.contains($0)
    }
    guard groupId != seedsFor || !missing.isEmpty else { return }
    seedsFor = groupId
    Task { [weak self, memberSeeds] in
      let loaded = await memberSeeds(groupId)
      guard let self, self.seedsFor == groupId else { return }
      self.seeds = loaded
      self.unknownDids.formUnion(missing.filter { loaded[$0] == nil })
    }
  }

  private func loadTitle(of groupId: String, participants: [GroupCallParticipant]) {
    loadSeeds(of: groupId, participants: participants)
    guard !isLocked else {
      title = nil
      titleFor = nil
      return
    }
    guard !groupId.isEmpty, groupId != titleFor else { return }
    titleFor = groupId
    Task { [weak self, groupName] in
      let name = await groupName(groupId)
      if self?.titleFor == groupId { self?.title = name }
    }
  }

  public func toggleMute() { Task { await calls.setMuted(!state.controls.muted) } }
  /// Set when turning the camera on found it refused, for the dialog that leads to Settings.
  var cameraRefused = false

  public func toggleCamera() {
    let on = !state.controls.camera
    Task {
      if on, await !CallCameraAccess.granted() {
        cameraRefused = true
        return
      }
      await calls.setCamera(on)
    }
  }
  public func flipCamera() { Task { await calls.flipCamera() } }
  public func hangUp() { Task { await calls.hangUp() } }

  func select(_ route: CallAudioRoute) {
    self.route = route
    route.select()
  }

  func toggleSpeaker() { select(route == .speaker ? .earpiece : .speaker) }

  func watchAudioRoute() async {
    refreshRoute()
    for await _ in NotificationCenter.default.notifications(
      named: AVAudioSession.routeChangeNotification)
    {
      refreshRoute()
    }
  }

  private func refreshRoute() {
    route = CallAudioRoute.current
    externalRoutes = CallAudioRoute.external
  }

  /// How long the end of a call stays on screen.
  static let endedShown = Duration.milliseconds(2_500)

  /// The connection while it is not up, else the time since it connected.
  func status(at now: Date) -> String {
    switch state.phase {
    case .joining: return L10n.string(.callConnecting)
    case .reconnecting: return L10n.string(.callReconnecting)
    case .idle, .active, .ended:
      let seconds = connectedAt.map { max(0, Int(now.timeIntervalSince($0))) } ?? 0
      return Self.elapsed(seconds)
    }
  }

  static func elapsed(_ seconds: Int) -> String {
    String(format: "%02d:%02d", seconds / 60, seconds % 60)
  }

  /// What the screen says once the call is over: why it failed, or that it ended.
  var endedKey: L10nKey { state.failure.map(Self.failureKey) ?? .callEnded }

  private static func failureKey(_ failure: GroupCallFailure) -> L10nKey {
    switch failure {
    case .gone: .gcallErrorGone
    case .needsSubscription: .gcallErrorNeedsSubscription
    case .unavailable: .gcallErrorUnavailable
    case .relayRequired: .groupCallRelayRequired
    case .connectionLost: .groupCallConnectionLost
    case .mainDeviceOnly: .gcallMainDeviceOnly
    }
  }

  /// The tiles in pages of six, so a large call is paged instead of shrunk.
  static let tilesPerPage = 6

  /// The pid of our own tile, which no participant has.
  static let ownPid = ""

  /// Our own tile first, named "You", with our camera and mute, then the participants.
  static func tiles(_ state: GroupCallState) -> [GroupCallParticipant] {
    let own = GroupCallParticipant(
      pid: ownPid, memberDid: "", name: L10n.string(.gcallYou), avatar: nil,
      muted: state.controls.muted, camera: state.controls.camera, speaking: false)
    return [own] + state.participants
  }

  static func pages(_ participants: [GroupCallParticipant]) -> [[GroupCallParticipant]] {
    stride(from: 0, to: participants.count, by: tilesPerPage).map {
      Array(participants[$0..<min($0 + tilesPerPage, participants.count)])
    }
  }

  /// The tile shown large in the speaker layout: the one the person chose, else the loudest
  /// speaker, else the first participant, else our own.
  static func focused(_ tiles: [GroupCallParticipant], chosen: String?) -> GroupCallParticipant? {
    tiles.first { $0.pid == chosen } ?? tiles.first { $0.speaking && $0.pid != ownPid }
      ?? (tiles.count > 1 ? tiles[1] : tiles.first)
  }
}

/// The group call over the app: the group's name with the time and the count of people, a grid of
/// tiles in pages of six or the speaker large, the people sheet, and the controls of the
/// one-to-one call, as Android draws it.
struct GroupCallScreen: View {
  /// How the call's people are laid out: a grid of pages, or the one who speaks large with the
  /// others in a row.
  private enum Layout {
    case grid
    case speaker
  }

  @Environment(\.nyxTheme) private var theme
  let model: GroupCallScreenModel
  @State private var layout = Layout.grid
  @State private var focusedPid: String?
  @State private var showsParticipants = false

  private static let stripTile: CGFloat = .ui(96)

  var body: some View {
    ZStack {
      LinearGradient(
        colors: [theme.colors.background.color, theme.colors.mediaScrim.color],
        startPoint: .top, endPoint: .bottom
      )
      .ignoresSafeArea()
      if model.state.phase == .ended {
        Text(L10n.string(model.endedKey))
          .nyxTextStyleInLineBox(NyxTypography.titleMedium)
          .foregroundStyle(theme.colors.content.color)
          .multilineTextAlignment(.center)
          .padding(NyxDimensions.spacingLarge)
      } else if model.isLocked {
        VStack(spacing: 0) {
          lockedStage
          controls
        }
      } else {
        VStack(spacing: 0) {
          header
          stage
            .padding(.horizontal, NyxDimensions.spacingSmall)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
          controls
        }
      }
      if showsParticipants, !model.isLocked {
        participantsSheet
      }
    }
    .task { await model.watchAudioRoute() }
    .cameraRefusedAlert(
      isPresented: Binding(get: { model.cameraRefused }, set: { model.cameraRefused = $0 })
    )
  }

  /// The call while the app is locked, as the one-to-one call shows itself then: its time, and
  /// nothing of the group, its people or their pictures.
  private var lockedStage: some View {
    VStack(spacing: NyxDimensions.textGap) {
      Text(L10n.string(.callCallerGeneric))
        .nyxTextStyleInLineBox(NyxTypography.titleLarge)
        .foregroundStyle(theme.colors.content.color)
      TimelineView(.periodic(from: model.connectedAt ?? .now, by: 1)) { context in
        Text(model.status(at: context.date))
          .nyxTextStyleInLineBox(NyxTypography.bodyLarge)
          .foregroundStyle(theme.colors.content.copy(alpha: 0.7).color)
      }
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity)
  }

  private var header: some View {
    HStack(spacing: NyxDimensions.spacingSmall) {
      VStack(alignment: .leading, spacing: NyxDimensions.textGapTight) {
        Text(model.title ?? "")
          .nyxTextStyleInLineBox(NyxTypography.titleMedium)
          .foregroundStyle(theme.colors.content.color)
          .lineLimit(1)
        Button {
          showsParticipants = true
        } label: {
          TimelineView(.periodic(from: model.connectedAt ?? .now, by: 1)) { context in
            Text(
              model.status(at: context.date) + " · "
                + L10n.string(.gcallParticipantsCount, model.state.participants.count + 1)
            )
            .nyxTextStyleInLineBox(NyxTypography.bodyMedium)
            .foregroundStyle(theme.colors.content.copy(alpha: 0.7).color)
          }
        }
        .buttonStyle(.plain)
      }
      .frame(maxWidth: .infinity, alignment: .leading)
      Button {
        layout = layout == .grid ? .speaker : .grid
      } label: {
        NyxIconView(icon: layout == .grid ? .users : .volume2, size: NyxDimensions.iconSizeMedium)
          .foregroundStyle(theme.colors.content.color)
          .frame(width: NyxDimensions.minTouchTarget, height: NyxDimensions.minTouchTarget)
          .contentShape(Circle())
      }
      .buttonStyle(.plain)
      .accessibilityLabel(L10n.string(layout == .grid ? .gcallViewSpeaker : .gcallViewGrid))
    }
    .padding(.horizontal, NyxDimensions.spacingMedium)
    .padding(.vertical, NyxDimensions.spacingSmall)
  }

  @ViewBuilder private var stage: some View {
    let tiles = GroupCallScreenModel.tiles(model.state)
    let sharer = model.state.participants.first { $0.pid == model.state.screenSharer }
    if tiles.count == 1 {
      Text(L10n.string(model.state.phase == .active ? .gcallWaiting : .callConnecting))
        .nyxTextStyleInLineBox(NyxTypography.bodyLarge)
        .foregroundStyle(theme.colors.content.copy(alpha: 0.7).color)
    } else if let sharer {
      VStack(spacing: NyxDimensions.spacingSmall) {
        GroupCallScreenTile(sharer: sharer)
        strip(Array(tiles.prefix(GroupCallScreenModel.tilesPerPage)), onTap: nil)
      }
    } else if layout == .grid {
      pager(GroupCallScreenModel.pages(tiles))
    } else if let focused = GroupCallScreenModel.focused(tiles, chosen: focusedPid) {
      VStack(spacing: NyxDimensions.spacingSmall) {
        GroupCallTile(participant: focused, seed: model.seed(of: focused))
        strip(
          Array(tiles.filter { $0.pid != focused.pid }.prefix(GroupCallScreenModel.tilesPerPage))
        ) { focusedPid = $0 }
      }
    }
  }

  private func strip(_ tiles: [GroupCallParticipant], onTap: ((String) -> Void)?) -> some View {
    ScrollView(.horizontal, showsIndicators: false) {
      HStack(spacing: NyxDimensions.spacingSmall) {
        ForEach(tiles) { tile in
          GroupCallTile(participant: tile, seed: model.seed(of: tile))
            .frame(width: Self.stripTile, height: Self.stripTile)
            .onTapGesture { onTap?(tile.pid) }
        }
      }
    }
    .frame(height: Self.stripTile)
  }

  private func pager(_ pages: [[GroupCallParticipant]]) -> some View {
    TabView {
      ForEach(Array(pages.enumerated()), id: \.offset) { _, page in
        grid(page)
      }
    }
    .tabViewStyle(.page(indexDisplayMode: .never))
  }

  /// One page: two tiles a row, and as many rows as a full page, so a page that is not full keeps
  /// its tiles the size of the full page.
  private func grid(_ page: [GroupCallParticipant]) -> some View {
    let rows = stride(from: 0, to: page.count, by: 2).map {
      Array(page[$0..<min($0 + 2, page.count)])
    }
    return VStack(spacing: NyxDimensions.spacingSmall) {
      ForEach(0..<(GroupCallScreenModel.tilesPerPage / 2), id: \.self) { index in
        HStack(spacing: NyxDimensions.spacingSmall) {
          if index < rows.count {
            ForEach(rows[index]) { GroupCallTile(participant: $0, seed: model.seed(of: $0)) }
            if rows[index].count == 1 { Color.clear }
          } else {
            Color.clear
          }
        }
      }
    }
  }

  /// The control row of the one-to-one call: hang-up in the middle, the microphone and the sound
  /// on its left, the camera and its flip on its right.
  private var controls: some View {
    let controls = model.state.controls
    return HStack(spacing: 0) {
      HStack(spacing: 0) {
        CallIconButton(
          label: L10n.string(controls.muted ? .callUnmute : .callMute), control: .mute,
          isOn: controls.muted, action: model.toggleMute
        )
        .frame(maxWidth: .infinity)
        CallSpeakerControl(
          route: model.route, externalRoutes: model.externalRoutes, toggle: model.toggleSpeaker,
          select: model.select
        )
        .frame(maxWidth: .infinity)
      }
      .frame(maxWidth: .infinity)
      CallCircleButton(
        label: L10n.string(.callHangUp), icon: .phoneFilled, rotation: .degrees(135),
        tone: .decline, action: model.hangUp)
      HStack(spacing: 0) {
        CallIconButton(
          label: L10n.string(controls.camera ? .callCameraOff : .callCameraOn),
          control: .camera, isOn: controls.camera, action: model.toggleCamera
        )
        .frame(maxWidth: .infinity)
        if controls.camera {
          CallIconButton(
            label: L10n.string(.callFlipCamera), control: .flip, action: model.flipCamera
          )
          .frame(maxWidth: .infinity)
        }
      }
      .frame(maxWidth: .infinity)
    }
    .padding(.vertical, NyxDimensions.spacingLarge)
    .background(theme.colors.background.color.ignoresSafeArea(edges: .bottom))
  }

  private func hideParticipants() { showsParticipants = false }

  private var participantsSheet: some View {
    BottomSheetModal(title: L10n.string(.gcallParticipants), onDismiss: hideParticipants) {
      ForEach(GroupCallScreenModel.tiles(model.state)) { participant in
        HStack(spacing: NyxDimensions.spacingMedium) {
          AvatarImage(
            name: GroupCallTile.name(participant), seed: model.seed(of: participant),
            imageURL: participant.avatar.flatMap(URL.init(string:)), size: .ui(40),
            cornerRadius: .ui(20))
          Text(GroupCallTile.name(participant))
            .nyxTextStyleInLineBox(NyxTypography.bodyLarge)
            .foregroundStyle(theme.colors.content.color)
            .lineLimit(1)
            .frame(maxWidth: .infinity, alignment: .leading)
          if participant.muted {
            NyxIconView(icon: .microphoneOffFilled, size: .ui(20))
              .foregroundStyle(theme.colors.content.color)
              .accessibilityLabel(L10n.string(.gcallMuted))
          }
        }
        .padding(NyxDimensions.spacingSmall)
      }
    }
  }
}

/// One participant: the camera when it is on, the avatar when not, the name with a muted mark,
/// and the accent ring while the participant speaks.
struct GroupCallTile: View {
  @Environment(\.nyxTheme) private var theme
  let participant: GroupCallParticipant
  /// What colours the participant's generated avatar.
  let seed: String

  private static let avatar: CGFloat = .ui(64)

  static func name(_ participant: GroupCallParticipant) -> String {
    participant.name.isEmpty
      ? L10n.string(.groupCallUnknownParticipant) : participant.name
  }

  var body: some View {
    ZStack(alignment: .bottomLeading) {
      RoundedRectangle(cornerRadius: NyxDimensions.cornerRadiusXLarge)
        .fill(theme.colors.content.copy(alpha: 0.06).color)
      if participant.camera {
        GroupCallVideoTile(
          pid: participant.pid == GroupCallScreenModel.ownPid ? nil : participant.pid
        )
        .clipShape(RoundedRectangle(cornerRadius: NyxDimensions.cornerRadiusXLarge))
      } else {
        AvatarImage(
          name: GroupCallTile.name(participant), seed: seed,
          imageURL: participant.avatar.flatMap(URL.init(string:)), size: Self.avatar,
          cornerRadius: Self.avatar / 2
        )
        .frame(maxWidth: .infinity, maxHeight: .infinity)
      }
      HStack(spacing: NyxDimensions.spacingXSmall) {
        if participant.muted {
          NyxIconView(icon: .microphoneOffFilled, size: .ui(16))
            .accessibilityLabel(L10n.string(.gcallMuted))
        }
        Text(Self.name(participant))
          .nyxTextStyleInLineBox(NyxTypography.bodySmall)
          .lineLimit(1)
      }
      .foregroundStyle(theme.colors.content.color)
      .padding(NyxDimensions.spacingSmall)
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .overlay {
      if participant.speaking {
        RoundedRectangle(cornerRadius: NyxDimensions.cornerRadiusXLarge)
          .stroke(theme.colors.accent.color, lineWidth: NyxDimensions.borderWidthMedium)
      }
    }
    .contentShape(RoundedRectangle(cornerRadius: NyxDimensions.cornerRadiusXLarge))
    .accessibilityElement(children: .combine)
  }
}

/// The one screen of the call, drawn whole and large, with the name of whoever shares it.
struct GroupCallScreenTile: View {
  @Environment(\.nyxTheme) private var theme
  let sharer: GroupCallParticipant

  var body: some View {
    ZStack(alignment: .bottomLeading) {
      RoundedRectangle(cornerRadius: NyxDimensions.cornerRadiusXLarge)
        .fill(theme.colors.content.copy(alpha: 0.06).color)
      PinchZoom(isEnabled: true) {
        GroupCallScreenVideo(pid: sharer.pid)
      }
      .clipShape(RoundedRectangle(cornerRadius: NyxDimensions.cornerRadiusXLarge))
      Text(L10n.string(.gcallScreenOf, GroupCallTile.name(sharer)))
        .nyxTextStyleInLineBox(NyxTypography.bodySmall)
        .foregroundStyle(theme.colors.content.color)
        .lineLimit(1)
        .padding(NyxDimensions.spacingSmall)
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity)
  }
}

/// The in-app ring: the group's name, Join and Not now, over the top of the app.
struct GroupCallRingBanner: View {
  let model: GroupCallRingModel
  let onJoin: () -> Void

  var body: some View {
    if let offer = model.offer {
      WhistleBanner(message: L10n.string(.gcallRingTitle)) {
        HStack {
          WhistleBannerAction(label: L10n.string(.groupCallRingDismiss), onClick: model.dismiss)
          WhistleBannerAction(label: L10n.string(.gcallJoin), onClick: onJoin)
        }
      }
    }
  }
}
