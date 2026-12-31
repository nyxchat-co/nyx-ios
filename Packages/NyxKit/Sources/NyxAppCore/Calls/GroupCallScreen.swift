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
  private(set) var visibility = CallVisibility.hidden
  public var isVisible: Bool { visibility.isShown }
  /// A group call was answered and is not joined yet: the screen says "Connecting" and nothing of
  /// the group, whose chat is not read by then.
  var isConnecting: Bool { answered && !isVisible && !isLocked }
  private var answered = false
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
  private let members: @Sendable (String) -> AsyncThrowingStream<[GroupMember], any Error>
  private let observeOwnPicture: @Sendable () -> AsyncThrowingStream<AttachmentImageRef?, any Error>
  /// The members of the call's group as its member list shows them, by group DID, followed while
  /// the call runs and the app is open.
  private var people: [String: GroupMember] = [:]
  private var ownPicture: AttachmentImageRef?
  private var peopleOf: String?
  private var peopleTasks: [Task<Void, Never>] = []
  private let locked: AsyncStream<Bool>
  private let answers: GroupCallAnswer?
  private let isOnScreen: @MainActor () -> Bool
  private let isInFront: @MainActor () -> Bool
  /// The wait before an ended call goes from the screen.
  private let endedShown: @MainActor () async -> Void
  private let onNeedsSubscription: @MainActor () -> Void
  /// The ended screen of a call in this group went, and the person came to it from outside the app.
  private let onReturn: @MainActor (_ groupId: String) -> Void
  private(set) var hideTask: Task<Void, Never>?
  private var cameFromOutside = CameFromOutside()
  private var titleFor: String?
  private var connectedFor: String?

  init(
    calls: any GroupCallsFacade,
    groupName: @escaping @Sendable (String) async -> String? = { _ in nil },
    members: @escaping @Sendable (String) -> AsyncThrowingStream<[GroupMember], any Error> = { _ in
      AsyncThrowingStream { $0.finish() }
    },
    observeOwnPicture:
      @escaping @Sendable () -> AsyncThrowingStream<
        AttachmentImageRef?, any Error
      > = { AsyncThrowingStream { $0.finish() } },
    locked: AsyncStream<Bool> = AsyncStream { $0.finish() },
    answers: GroupCallAnswer? = nil,
    isOnScreen: @escaping @MainActor () -> Bool = { true },
    isInFront: @escaping @MainActor () -> Bool = { true },
    endedShown: @escaping @MainActor () async -> Void = {
      try? await Task.sleep(for: .milliseconds(2_500))
    },
    onNeedsSubscription: @escaping @MainActor () -> Void,
    onReturn: @escaping @MainActor (_ groupId: String) -> Void = { _ in }
  ) {
    self.calls = calls
    self.groupName = groupName
    self.members = members
    self.observeOwnPicture = observeOwnPicture
    self.locked = locked
    self.answers = answers
    self.isOnScreen = isOnScreen
    self.isInFront = isInFront
    self.endedShown = endedShown
    self.onNeedsSubscription = onNeedsSubscription
    self.onReturn = onReturn
  }

  public func observe() async {
    async let locks: Void = observeLocks()
    async let _ = observeAnswers()
    var isFirst = true
    for await next in calls.observeState() {
      // A call that had ended before this screen watched is not news
      let endedBefore = isFirst && next.phase == .ended
      isFirst = false
      let before = state.phase
      state = next
      follow(next)
      hideTask?.cancel()
      switch next.phase {
      case .idle:
        visibility = .hidden
      case .joining, .active, .reconnecting:
        visibility = .shown
      case .ended
      // An ended call that left the screen stays off it
      where (before == .ended && !isVisible)
        || (next.failure != .needsSubscription && (endedBefore || !isOnScreen())):
        endUnseen(next)
      case .ended:
        visibility = .endedShown
        if next.failure == .needsSubscription, before != .ended { onNeedsSubscription() }
        hideTask = Task { [weak self, endedShown] in
          await endedShown()
          if !Task.isCancelled { await self?.leaveEnded(next) }
        }
      }
    }
    await locks
  }

  private func leaveEnded(_ call: GroupCallState) async {
    visibility = .hidden
    guard connectedFor == call.callId, let answers,
      await answers.wasJoinedFromOutside(call.callId),
      // The next call can begin while the answer is asked
      !Task.isCancelled
    else { return }
    cameFromOutside.joined(call.groupId)
    visibility = cameFromOutside.screenOver(isReachable: isInFront() || isLocked)
    if case .returning(let groupId) = visibility { onReturn(groupId) }
  }

  private func endUnseen(_ call: GroupCallState) {
    visibility = .hidden
    if isLocked { hideTask = Task { [weak self] in await self?.leaveEnded(call) } }
  }

  /// The app went to the background: an ended call does not wait there for the person's return.
  func leftScreen() {
    guard state.phase == .ended, state.failure != .needsSubscription else { return }
    hideTask?.cancel()
    endUnseen(state)
  }

  private func observeLocks() async {
    for await locked in locked {
      isLocked = locked
      loadTitle(of: state.groupId)
    }
  }

  private func observeAnswers() async {
    guard let answers else { return }
    for await next in await answers.observe() { answered = next != nil }
  }

  /// Keeps the title and the connect time of the call `next` is about.
  private func follow(_ next: GroupCallState) {
    if next.phase == .active, connectedFor != next.callId {
      connectedFor = next.callId
      connectedAt = .now
    } else if next.phase == .idle {
      connectedFor = nil
      connectedAt = nil
    }
    loadTitle(of: next.groupId)
  }

  /// What colours the tile of `participant`: the seed of the member they are, else their DID. Our
  /// own tile takes the seed of our own avatar.
  func seed(of participant: GroupCallParticipant) -> String {
    if participant.pid == Self.ownPid { return AvatarGradient.ownSeed }
    return people[participant.memberDid]?.avatarSeed ?? participant.memberDid
  }

  private func followPeople(of groupId: String) {
    let wanted = isLocked || groupId.isEmpty || state.phase == .ended ? nil : groupId
    guard wanted != peopleOf else { return }
    peopleOf = wanted
    for task in peopleTasks { task.cancel() }
    peopleTasks = []
    people = [:]
    ownPicture = nil
    guard let wanted else { return }
    // The tiles keep the names the call itself knows when either read fails
    peopleTasks = [
      Task { [weak self, members] in
        do {
          for try await list in members(wanted) { self?.show(list, in: wanted) }
        } catch {}
      },
      Task { [weak self, observeOwnPicture] in
        do {
          for try await picture in observeOwnPicture() { self?.show(own: picture, in: wanted) }
        } catch {}
      },
    ]
  }

  private func show(_ list: [GroupMember], in groupId: String) {
    guard peopleOf == groupId else { return }
    people = Dictionary(list.map { ($0.groupDid, $0) }, uniquingKeysWith: { first, _ in first })
  }

  private func show(own picture: AttachmentImageRef?, in groupId: String) {
    guard peopleOf == groupId else { return }
    ownPicture = picture
  }

  private func loadTitle(of groupId: String) {
    followPeople(of: groupId)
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
  public func hangUp() {
    let declines = isConnecting
    Task {
      if declines { await answers?.decline() }
      await calls.hangUp()
    }
  }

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

  /// The connection while it is not up, else the time since it connected.
  func status(at now: Date) -> String {
    if isConnecting { return L10n.string(.callConnecting) }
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
    case .rateLimited: .gcallErrorRateLimited
    case .busy: .gcallErrorBusy
    case .unavailable: .gcallErrorUnavailable
    case .relayRequired: .groupCallRelayRequired
    case .connectionLost: .groupCallConnectionLost
    case .mainDeviceOnly: .gcallMainDeviceOnly
    case .notReady: .gcallNotReadyHere
    }
  }

  /// The member to say has to update, by the name the group's member list shows; nil when there
  /// is none, and while the app is locked.
  var outdatedName: String? {
    guard !isLocked, let outdated = state.needsUpdate else { return nil }
    let name = people[outdated.memberDid]?.nickname ?? outdated.name
    return name.isEmpty ? L10n.string(.groupCallUnknownParticipant) : name
  }

  /// The tiles in pages of six, so a large call is paged instead of shrunk.
  static let tilesPerPage = 6

  /// The pid of our own tile, which no participant has.
  static let ownPid = ""

  /// Our own tile first, named "You", with our picture, camera and mute, then the participants as
  /// the group's member list shows them.
  var tiles: [GroupCallParticipant] {
    let own = GroupCallParticipant(
      pid: Self.ownPid, memberDid: "", name: L10n.string(.gcallYou), picture: ownPicture,
      muted: state.controls.muted, camera: state.controls.camera, speaking: false)
    return [own]
      + state.participants.map { participant in
        var shown = participant
        if let member = people[participant.memberDid] {
          shown.name = member.nickname ?? participant.name
          shown.picture = member.picture
        }
        return shown
      }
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

  private var listsPeople: Bool { showsParticipants && !model.isLocked }

  var body: some View {
    ZStack {
      LinearGradient(
        colors: [theme.colors.background.color, theme.colors.mediaScrim.color],
        startPoint: .top, endPoint: .bottom
      )
      .ignoresSafeArea()
      Group {
        if model.isConnecting {
          VStack(spacing: 0) {
            nameAndStatus(L10n.string(.groupCallTitle))
            hangUpButton.padding(.vertical, NyxDimensions.spacingLarge)
          }
        } else if model.state.phase == .ended {
          Text(L10n.string(model.endedKey))
            .nyxTextStyleInLineBox(NyxTypography.titleMedium)
            .foregroundStyle(theme.colors.content.color)
            .multilineTextAlignment(.center)
            .padding(NyxDimensions.spacingLarge)
        } else if model.isLocked {
          VStack(spacing: 0) {
            // As the one-to-one call shows itself then: its time, and nothing of the group, its
            // people or their pictures
            nameAndStatus(L10n.string(.callCallerGeneric))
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
      }
      .modalBlur(listsPeople)
      if listsPeople { participantsSheet }
    }
    .task { await model.watchAudioRoute() }
    .cameraRefusedAlert(
      isPresented: Binding(get: { model.cameraRefused }, set: { model.cameraRefused = $0 })
    )
  }

  private func nameAndStatus(_ name: String) -> some View {
    VStack(spacing: NyxDimensions.textGap) {
      Text(name)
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
    let tiles = model.tiles
    let sharer = tiles.first { $0.pid == model.state.screenSharer }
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
          GroupCallTile(participant: tile, seed: model.seed(of: tile), isInStrip: true)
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
    VStack(spacing: 0) {
      if let name = model.outdatedName {
        Text(L10n.string(.gcallNeedsUpdate, name))
          .nyxTextStyleInLineBox(NyxTypography.bodyMedium)
          .foregroundStyle(theme.colors.content.copy(alpha: 0.7).color)
          .multilineTextAlignment(.center)
          .padding(.top, NyxDimensions.spacingMedium)
          .padding(.horizontal, NyxDimensions.spacingLarge)
      }
      if model.state.controls.muted {
        Text(L10n.string(.gcallMicrophoneOff))
          .nyxTextStyleInLineBox(NyxTypography.bodyMedium)
          .foregroundStyle(theme.colors.content.copy(alpha: 0.7).color)
          .padding(.top, NyxDimensions.spacingMedium)
      }
      controlRow
    }
    .frame(maxWidth: .infinity)
    .background(theme.colors.background.color.ignoresSafeArea(edges: .bottom))
  }

  private var controlRow: some View {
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
      hangUpButton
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
  }

  private var hangUpButton: some View {
    CallCircleButton(
      label: L10n.string(.callHangUp), icon: .phoneFilled, rotation: .degrees(135),
      tone: .decline, action: model.hangUp)
  }

  private func hideParticipants() { showsParticipants = false }

  private var participantsSheet: some View {
    BottomSheetModal(title: L10n.string(.gcallParticipants), onDismiss: hideParticipants) {
      ForEach(model.tiles) { participant in
        HStack(spacing: NyxDimensions.spacingMedium) {
          AvatarImage(
            name: GroupCallTile.name(participant), seed: model.seed(of: participant),
            picture: participant.picture, size: .ui(40), cornerRadius: .ui(20))
          GroupCallNameLine(
            text: GroupCallTile.label(participant), name: GroupCallTile.name(participant),
            style: NyxTypography.bodyLarge
          )
          .foregroundStyle(theme.colors.content.color)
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
  /// A tile of the strip is too narrow for more than the name; VoiceOver still reads it all.
  var isInStrip = false

  private static let avatar: CGFloat = .ui(64)

  static func name(_ participant: GroupCallParticipant) -> String {
    participant.name.isEmpty
      ? L10n.string(.groupCallUnknownParticipant) : participant.name
  }

  /// What is written under a participant: a member's second device is told apart from the first.
  static func label(_ participant: GroupCallParticipant) -> String {
    participant.otherDevice
      ? L10n.string(.gcallOtherDevice, name(participant)) : name(participant)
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
          picture: participant.picture, size: Self.avatar,
          cornerRadius: Self.avatar / 2
        )
        .frame(maxWidth: .infinity, maxHeight: .infinity)
      }
      HStack(spacing: NyxDimensions.spacingXSmall) {
        if participant.muted {
          NyxIconView(icon: .microphoneOffFilled, size: .ui(16))
            .accessibilityLabel(L10n.string(.gcallMuted))
        }
        GroupCallNameLine(
          text: isInStrip ? Self.name(participant) : Self.label(participant),
          name: Self.name(participant), style: NyxTypography.bodySmall,
          spoken: Self.label(participant))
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

/// A line that says who is shown. Where it is too long the name in it is shortened first, and what
/// the line says beside the name only where that alone does not fit.
struct GroupCallNameLine: View {
  let text: String
  let name: String
  let style: NyxTextStyle
  /// What VoiceOver reads where the line shows less; nil for `text`.
  var spoken: String?

  /// `text` cut around the first place `name` stands in it; all of it as the name when it does
  /// not.
  static func parts(_ text: String, name: String) -> (before: String, name: String, after: String) {
    guard let range = text.range(of: name, options: .literal) else { return ("", text, "") }
    return (String(text[..<range.lowerBound]), name, String(text[range.upperBound...]))
  }

  var body: some View {
    let parts = Self.parts(text, name: name)
    HStack(spacing: 0) {
      if !parts.before.isEmpty { line(parts.before).layoutPriority(1) }
      line(parts.name)
      if !parts.after.isEmpty { line(parts.after).layoutPriority(1) }
    }
    // Read by VoiceOver as one label
    .accessibilityElement(children: .ignore)
    .accessibilityLabel(spoken ?? text)
  }

  private func line(_ part: String) -> some View {
    Text(part).nyxTextStyleInLineBox(style).lineLimit(1)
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
      GroupCallNameLine(
        text: L10n.string(.gcallScreenOf, GroupCallTile.label(sharer)),
        name: GroupCallTile.name(sharer), style: NyxTypography.bodySmall
      )
      .foregroundStyle(theme.colors.content.color)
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
