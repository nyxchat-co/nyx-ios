import Foundation
import NyxCall
import NyxCallProtocol
import NyxData
import NyxDomain
import NyxFoundation
import NyxGroupCall
import NyxL10n
import NyxPersistence
import UIKit

/// Group calls (`docs/protocols/group-calls.md`): the manager of the one call in progress, over the
/// mediator gate, the SFU room, the pairwise ratchet sessions and the shared CallKit provider.
extension AppContainer {
  var groupCallGate: GroupCallGate {
    single {
      GroupCallGate(
        client: mediatorControlClient, mailboxControl: mailboxLinks,
        isMailbox: { [unowned self] in try await accountLinks.carries($0) },
        bringUpMailbox: { [unowned self] in
          await mailboxLinks.awaitUp($0, timeout: AppConstants.Mailbox.bringUpTimeout)
        },
        funding: SessionPayFunding(funder: { [unowned self] in session().pay.funder }),
        isPayEnforced: { [unowned self] in session().pay.engine.isEnforced },
        clearnet: ClearnetGroupCallJoin(
          session: pinnedSession.session, gate: clearnetGate, origin: mediatorOrigin),
        onion: OnionGroupCallJoin(route: mainOnionRoute))
    }
  }

  var groupCallHidden: GroupCallHiddenCalls { single { GroupCallHiddenCalls() } }

  /// The facade of the screens over the manager.
  public var groupCallsService: any GroupCallsFacade { groupCalls }

  private var groupCalls: GroupCallsService {
    single {
      GroupCallsService(
        manager: groupCallManager,
        store: { SessionGroupCallStore(store: { [unowned self] in session().groupCallStore }) },
        offered: { [unowned self] in groupCallGate.isOffered },
        nowMs: { Int64(Date().timeIntervalSince1970 * 1000) },
        microphone: { [unowned self] in await callMicrophone.allows() },
        answeredAt: { [unowned self] in await groupCallAnswer.answeredAt(callId: $0) },
        joined: { [notifier = incomingNotifier] in notifier.clearIncoming([.missedGroupCall]) },
        hidden: groupCallHidden)
    }
  }

  /// The answered ring of a group call on its way into the call. Making it reads no session: it is
  /// made at launch, when the app may be locked.
  var groupCallAnswer: GroupCallAnswer {
    single {
      let answer = GroupCallAnswer(
        ports: GroupCallAnswer.Ports(
          join: { [unowned self] callId, warned, ring in
            await groupCallsService.join(callId: callId, warned: warned, from: .ring(ring))
          },
          isLive: { [unowned self] callId in
            (try? await session().groupCallStore.call(callId: callId))?.isLive == true
          },
          isLocked: isAppLocked,
          end: { [system = callKitSystem] uuid, reason in
            await system.reportEnded(uuid: uuid, reason: reason)
          },
          hangUp: { [unowned self] uuid in
            await callKitSystem.requestEnd(uuid: uuid)
            // The system tells it too, unless it has let go of the call already
            await groupRings.systemEvent(.end(uuid, .system))
          },
          leavesTor: { [unowned self] in mediatorRouteRepository.isTorForAll },
          isAppActive: { await MainActor.run { UIApplication.shared.applicationState == .active } },
          isOnScreen: {
            await MainActor.run { UIApplication.shared.applicationState != .background }
          },
          showConfirmNeeded: {
            await CallConfirmNotice.show($0, title: L10n.string(.callConfirmNeeded))
          },
          holdSession: holdSession,
          backgroundTime: UIKitAppLockBackgroundTime(taskName: "nyx-call-answer"),
          nowMs: { Int64(Date().timeIntervalSince1970 * 1000) }))
      // The lock gives a held answer up. A park does not: it comes with every longer stay behind
      // another app, and a return inside the lock deadline asks no PIN
      Task { [locks = authenticationStateManager.observeSessionLock()] in
        for await lock in locks where lock == .locked { await answer.cancel() }
      }
      return answer
    }
  }

  /// Locked and not parked, read from the session itself: a lock whose close is held back leaves
  /// it authenticated, and its event can still be on its way. A lock deadline that passed with no
  /// lock run yet locks here.
  var isAppLocked: @Sendable () -> Bool {
    { [state = authenticationStateManager, observer = appLockObserver] in
      observer.checkLockDeadline()
      return state.lockState == .locked
    }
  }

  /// Holds the close of the session back, as a backup does, or gives that hold back.
  var holdSession: @Sendable (Bool) -> Void {
    { [work = backupWorkHold] in $0 ? work.acquire() : work.release() }
  }

  private func isInOneToOneCall() async -> Bool {
    let phase = await callController.state.phase
    return phase != .idle && phase != .ended
  }

  /// Whether a group call is on, one whose ring was answered and is not joined yet included.
  func isInGroupCall() async -> Bool {
    // The answer first: it lets go only once the manager has the call
    if await groupCallAnswer.isHolding { return true }
    return await groupCallManager.isInCall
  }

  /// Whether nothing of a call is written from the DID this device would sit in the calls of
  /// `groupId` as (`isCallHeld`).
  func isGroupSeatHeld(groupId: String) async -> Bool {
    let seats = DeviceGroupCallSeats(
      directory: session().deviceDirectory, store: session().deviceStore)
    guard let root = try? await session().groupMemberStore.getOurGroupDid(groupId: groupId),
      let seat = await seats.standing(root: root)
    else { return false }
    return await isCallHeld(at: seat)
  }

  /// The rings of group calls, a start's and a VoIP push's.
  var groupRings: GroupRings {
    single {
      let rings = GroupRings(
        ports: GroupRings.Ports(
          takeRing: { [controller = callController] in
            await controller.takeGenericRing(ringID: $0, onlyAnswered: $1)
          },
          ringOutcome: { [controller = callController] in
            await controller.ringOutcome(ringID: $0)
          },
          readRing: { [controller = callController] in await controller.handle(.ringRead(id: $0)) },
          call: { [unowned self] in try? await session().groupCallStore.call(callId: $0) },
          queueSteps: { [socket = webSocketManager] in socket.idleQueueSteps },
          chat: { [unowned self] id in
            guard let chat = try? await session().messageRepository.getConversationById(id)
            else { return nil }
            return (chat.isMuted || chat.isHidden, chat.participants.count)
          },
          ourDid: { [unowned self] id in
            // A ring goes to the DID whose key rang: on a linked device its own, not the root
            guard let root = try? await session().groupMemberStore.getOurGroupDid(groupId: id)
            else { return nil }
            return try? await session().deviceDirectory.speakingDid(root)
          },
          firstWriteHeld: { [unowned self] id in await isGroupSeatHeld(groupId: id) },
          rootOf: { [unowned self] did in
            (try? await session().ratchetService.rootOf(did)) ?? did
          },
          groupName: { [unowned self] in await groupName($0) },
          inOneToOneCall: { [unowned self] in await isInOneToOneCall() },
          inGroupCall: { [unowned self] in await isInGroupCall() },
          isLocked: isAppLocked,
          isSessionOpen: { [state = authenticationStateManager, observer = appLockObserver] in
            observer.checkLockDeadline()
            return state.lockState == .open
          },
          report: { [system = callKitSystem] uuid, video in
            (try? await system.reportGroupRing(
              uuid: uuid, hasVideo: video, name: L10n.string(.groupCallTitle))) != nil
          },
          show: { [system = callKitSystem] uuid, video in
            system.reportGroupRing(
              uuid: uuid, updatedTo: L10n.string(.groupCallTitle), hasVideo: video)
          },
          answerSystem: { [system = callKitSystem] in await system.requestAnswer(uuid: $0) },
          end: { [system = callKitSystem] uuid, reason in
            await system.reportEnded(uuid: uuid, reason: reason)
          },
          waits: { [answer = groupCallAnswer] callId, uuid, isWarned, atPin in
            await answer.waits(callId: callId, system: uuid, isWarned: isWarned, atPin: atPin)
          },
          waitIsOver: { [answer = groupCallAnswer] in await answer.waitIsOver(system: $0) },
          answered: { [answer = groupCallAnswer] callId, uuid in
            await answer.answered(callId: callId, system: uuid)
          },
          failed: { [answer = groupCallAnswer] in answer.failures.send($0) },
          callEnded: { [answer = groupCallAnswer] in await answer.callEnded($0) },
          notify: { [notifier = incomingNotifier] in notifier.notifyIncoming($0) },
          clearStray: { [unowned self] in await clearReadChatNotice() },
          notifyMissed: { [notifier = incomingNotifier] in
            notifier.notifyMissed(.missedGroupCall, callID: $0)
          },
          withdrawMissed: { [notifier = incomingNotifier] in
            notifier.withdrawMissed(.missedGroupCall, callID: $0)
          },
          tell: { [unowned self] word, groupId, ageMs in
            await tellCallHandled(word, groupId: groupId, ageMs: ageMs)
          },
          peek: { [unowned self] in await groupCallManager.peek($0) },
          holdRoute: { [unowned self] in await groupCallManager.holdRoute(of: $0) },
          releaseRoute: { [unowned self] in await groupCallManager.releaseRoute(of: $0) },
          holdSession: holdSession,
          monotonicMs: { [start = ContinuousClock.now] in
            (ContinuousClock.now - start).wholeMilliseconds
          }))
      rings.follow(locks: authenticationStateManager.observeSessionLock())
      return rings
    }
  }

  /// From the first login on, what the session records rings or notifies, with a scene or without
  /// one. The session is made once in a process, and so is this.
  func followGroupCalls() {
    _ = single("followGroupCalls") { () -> Bool in
      let repository = session().groupCallRepository
      groupRings.follow(
        starts: repository.incoming.read(), ends: repository.ended.read(),
        joins: groupCallsService.observeState())
      return true
    }
  }

  /// The system call that rings for `callId`, answered now, or the one whose answer waits.
  private func takeGroupRing(of callId: String) async -> UUID? {
    if let answered = await groupCallAnswer.take(callId) { return answered }
    let ringing = await groupRings.take(callId)
    if let ringing { await callKitSystem.requestAnswer(uuid: ringing) }
    return ringing
  }

  /// Takes "New message" off the screen when no chat has anything unread.
  func clearReadChatNotice() async {
    if (try? await session().conversationStore.getUnreadTotal()) == 0 {
      incomingNotifier.clearIncoming([.chat])
    }
  }

  /// The name of the group `groupId`, the title of its call's ring and screen.
  func groupName(_ groupId: String) async -> String? {
    try? await session().messageRepository.getConversationById(groupId)?.name
  }

  /// The members of the group `groupId` as its member list shows them, for the tiles of its call.
  func groupMembers(_ groupId: String) -> AsyncThrowingStream<[GroupMember], any Error> {
    session().groupRepository.getGroupMembers(groupId: groupId)
  }

  /// Our own picture, for our own row and tile.
  func ownPicture() -> AsyncThrowingStream<AttachmentImageRef?, any Error> {
    session().accountStore.observePicture()
  }

  /// What the app shows of a group ring: the offer and the IP question.
  @MainActor public func makeGroupCallRingModel() -> GroupCallRingModel {
    GroupCallRingModel(
      rings: groupRings, answers: groupCallAnswer,
      locks: { [state = authenticationStateManager] in state.observeSessionLock() })
  }

  /// The group call in progress and everything the screens ask of it.
  public var groupCallManager: GroupCallManager {
    single {
      let manager = GroupCallManager(
        gate: groupCallGate,
        store: SessionGroupCallStore(store: { [unowned self] in session().groupCallStore }),
        outbox: SessionGroupCallOutbox(
          outbox: { [unowned self] in session().controlOutboxRepository }),
        context: { [unowned self] groupId in
          guard
            let conversation = try? await session().messageRepository.getConversationById(groupId),
            let ours = conversation.participants.first(where: \.isCurrentUser)
          else { return nil }
          let members = Dictionary(
            conversation.participants.map {
              ($0.userId, GroupCallMemberInfo(name: $0.displayName))
            }, uniquingKeysWith: { first, _ in first })
          return GroupCallContext(ourDid: ours.userId, members: members)
        },
        members: { [unowned self] groupId in
          let repository = session().messageRepository
          let (stream, continuation) = AsyncStream.makeStream(of: Set<String>.self)
          let task = Task {
            do {
              for try await conversations in repository.getConversationsIncludingHidden() {
                guard let group = conversations.first(where: { $0.id == groupId }) else { continue }
                continuation.yield(Set(group.participants.map(\.userId)))
              }
            } catch {}
            continuation.finish()
          }
          continuation.onTermination = { _ in task.cancel() }
          return stream
        },
        makeMedia: { LiveKitGroupCallMedia() },
        makeChannel: { [unowned self] seatDid in
          RatchetGroupCallKeyChannel(
            service: session().ratchetService, ringKeys: session().groupRingKeyStore,
            ourDid: seatDid)
        },
        system: CallKitGroupCallSystem(system: callKitSystem),
        seats: SessionGroupCallSeats(seats: { [unowned self] in
          let rule = session().linkedCallRule
          return DeviceGroupCallSeats(
            directory: session().deviceDirectory, store: session().deviceStore,
            mayCall: { await rule.allows($0) })
        }),
        isOnMailbox: { [unowned self] in await isOnMailbox($0) },
        firstWriteHeld: { [unowned self] in await session().firstWriteWait.holds($0) },
        keepPairsHeld: { [unowned self] in session().ratchetService.keepHeld() },
        releasePairs: { [unowned self] in await session().ratchetService.releaseHeld() },
        introduce: { [unowned self] groupId in
          let members = session().groupMemberStore
          guard let root = try? await members.getOurGroupDid(groupId: groupId),
            let others = try? await members.getOtherMemberDids(groupId: groupId)
          else { return true }
          return await session().introductions.tellMembers(
            others, of: groupId, ourRoot: root, wait: Introductions.callWait)
        },
        leavesTor: { [unowned self] in mediatorRouteRepository.isTorForAll },
        isLocked: isAppLocked,
        holdSession: holdSession, takeRing: { [unowned self] in await takeGroupRing(of: $0) },
        isBusy: { [unowned self] callId in
          if await isInOneToOneCall() { return true }
          return await groupCallAnswer.isHolding(otherThan: callId)
        },
        hide: { [hidden = groupCallHidden] in hidden.hideForGood($0) },
        callToJoin: { [unowned self] in await groupCalls.callToJoin(groupId: $0, except: $1) })
      Task { [routes = mediatorRouteRepository] in
        for await _ in routes.torForAll() { await manager.routeChanged() }
      }
      let controller = callController
      let answer = groupCallAnswer
      Task {
        await controller.setOtherSystemEvents { [unowned self] event in
          await groupRings.systemEvent(event)
          switch event {
          case .end(let uuid, _):
            await answer.systemEnded(uuid)
            // The end goes out to the group, and the events of the next call do not wait for it
            Task { await manager.systemEnded(uuid) }
          case .mute(let uuid, let muted): await manager.systemMuted(uuid, muted)
          case .startRefused(let uuid): Task { await manager.systemRefused(uuid) }
          case .reset:
            await answer.cancel()
            Task { await groupCallsService.hangUp() }
          default: break
          }
        }
      }
      return manager
    }
  }
}

/// `GroupCallSystem` on the app's one CallKit provider: an outgoing call with the generic handle,
/// or the call that rang.
struct CallKitGroupCallSystem: GroupCallSystem {
  let system: CallKitSystem

  func reportStarted(uuid: UUID, hasVideo: Bool) async {
    await system.reportGroupStarted(
      uuid: uuid, hasVideo: hasVideo, name: L10n.string(.groupCallTitle))
  }

  func reportConnected(uuid: UUID) async { await system.reportConnected(uuid: uuid) }

  func reportEnded(uuid: UUID, failed: Bool) async {
    await system.reportEnded(uuid: uuid, reason: failed ? .failed : .remoteEnded)
  }

  func isOn(uuid: UUID) async -> Bool { system.isOn(uuid: uuid) }
}

/// `GroupCallKeyChannel` over the pairwise ratchet sessions of the DID we sit under. A session a
/// member's first key makes is held until after the call, and owes its pair our ring key again.
struct RatchetGroupCallKeyChannel: GroupCallKeyChannel {
  let service: RatchetService
  let ringKeys: GroupRingKeyStore
  let ourDid: String

  func seal(_ plaintext: Data, for seatDid: String) async -> Data? {
    try? await service.encrypt(ourDid: ourDid, peerDid: seatDid, plaintext: plaintext)
  }

  func open(
    _ ciphertext: Data, from seatDid: String, accept: @escaping @Sendable (Data) -> Bool
  ) async -> Data? {
    await service.openLive(
      ourDid: ourDid, peerDid: seatDid, ciphertext: ciphertext, accept: accept,
      held: { [ringKeys] peer in _ = try await ringKeys.clearSent(did: peer) })
  }
}

/// `GroupCallSeats` over the session's database, which exists only once the session does.
struct SessionGroupCallSeats: GroupCallSeats {
  let seats: @Sendable () -> DeviceGroupCallSeats

  func ours(root: String) async -> String? { await seats().ours(root: root) }
  func standing(root: String) async -> String? { await seats().standing(root: root) }
  func of(roots: [String]) async -> [String: String] { await seats().of(roots: roots) }
  func siblings(root: String, ours: String) async -> Set<String> {
    await seats().siblings(root: root, ours: ours)
  }
  func changes(ours: String) -> AsyncStream<[String: Data]> { seats().changes(ours: ours) }
}

/// `GroupCallStore` over the session's database, which exists only once the session does.
struct SessionGroupCallStore: GroupCallStore {
  let store: @Sendable () -> GRDBGroupCallStore

  func insertIfAbsent(_ call: GroupCall) async throws -> Bool {
    try await store().insertIfAbsent(call)
  }
  func call(callId: String) async throws -> GroupCall? { try await store().call(callId: callId) }
  func live(groupId: String) async throws -> [GroupCall] {
    try await store().live(groupId: groupId)
  }
  func observeCalls(groupId: String) -> AsyncStream<[GroupCall]> {
    store().observeCalls(groupId: groupId)
  }
  func markJoined(callId: String, at: Int64) async throws {
    try await store().markJoined(callId: callId, at: at)
  }
  func end(callId: String, at: Int64) async throws -> Bool {
    try await store().end(callId: callId, at: at)
  }
  func expire(startedBefore before: Int64, at: Int64) async throws {
    try await store().expire(startedBefore: before, at: at)
  }
}

/// `GroupCallOutbox` over the session's control outbox.
struct SessionGroupCallOutbox: GroupCallOutbox {
  let outbox: @Sendable () -> ControlOutboxRepositoryImpl

  func oweGroupCallStart(_ start: GroupCallStartBody) async throws {
    try await outbox().oweGroupCallStart(start)
  }
  func oweGroupCallEnd(groupId: String, callId: String) async throws {
    try await outbox().oweGroupCallEnd(groupId: groupId, callId: callId)
  }
  func flushGroupCalls() async { await outbox().flushGroupCalls() }
  func groupStartLeft(_ callId: String) async -> Bool { await outbox().groupStartLeft(callId) }
}
