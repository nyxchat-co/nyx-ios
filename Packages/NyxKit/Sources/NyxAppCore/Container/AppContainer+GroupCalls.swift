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

  /// CallKit's answer and end of a group ring, which arrive among the provider's events the
  /// one-to-one call does not own.
  var groupRingEvents: GroupRingEvents { single { GroupRingEvents() } }

  /// The calls that rang on this phone, so the in-app ring and a push's ring never both ring one.
  var groupRingClaims: GroupRingClaims { single { GroupRingClaims() } }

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
          end: { [system = callKitSystem] uuid, reason in
            await system.reportEnded(uuid: uuid, reason: reason)
          },
          hangUp: { [unowned self] uuid in
            await callKitSystem.requestEnd(uuid: uuid)
            // The system tells it too, unless it has let go of the call already
            await groupPushRing.systemEvent(.end(uuid))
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

  /// The ring of a group call that a VoIP push woke the phone for (`docs/protocols/group-calls.md`,
  /// "Ring wake").
  var groupPushRing: GroupPushRing {
    single {
      let ring = GroupPushRing(
        ports: GroupPushRing.Ports(
          takeRing: { [controller = callController] in
            await controller.takeGenericRing(ringID: $0)
          },
          isDeclined: { [controller = callController] in
            await controller.hasDeclined(ringID: $0)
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
            try? await session().groupMemberStore.getOurGroupDid(groupId: id)
          },
          rootOf: { [unowned self] did in
            (try? await session().ratchetService.rootOf(did)) ?? did
          },
          busy: { [unowned self] in await isInGroupCall() },
          claims: groupRingClaims,
          ring: { [system = callKitSystem] uuid, video in
            system.reportGroupRing(
              uuid: uuid, updatedTo: L10n.string(.groupCallTitle), hasVideo: video)
          },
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
          notify: { [notifier = incomingNotifier] in notifier.notifyIncoming($0) },
          clearStray: { [unowned self] in await clearReadChatNotice() },
          peek: { [unowned self] in await groupCallManager.peek($0) },
          holdRoute: { [unowned self] in await groupCallManager.holdRoute(of: $0) },
          releaseRoute: { [unowned self] in await groupCallManager.releaseRoute(of: $0) },
          holdSession: holdSession,
          monotonicMs: { [start = ContinuousClock.now] in
            (ContinuousClock.now - start).wholeMilliseconds
          }))
      Task { [locks = authenticationStateManager.observeSessionLock()] in
        for await lock in locks where lock == .locked { await ring.appLocked() }
      }
      return ring
    }
  }

  /// The system call that rings for `callId`, answered now, or the one whose answer waits.
  private func takeGroupRing(of callId: String) async -> UUID? {
    if let answered = await groupCallAnswer.take(callId) { return answered }
    var ringing = await groupPushRing.take(callId)
    if ringing == nil { ringing = await groupRingEvents.model?.take(callId) }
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

  /// The ring over the starts the session records: CallKit's incoming call and the in-app offer.
  @MainActor public func makeGroupCallRingModel() -> GroupCallRingModel {
    GroupCallRingModel(
      incoming: { [unowned self] in session().groupCallRepository.incoming.read() },
      facade: groupCallsService,
      answers: groupCallAnswer,
      groupName: { [unowned self] in await groupName($0) },
      claim: { [claims = groupRingClaims] in claims.claim($0) },
      inCall: { [unowned self] in
        // In the order a push's call moves, from the controller to the push ring to the answer, so
        // it is never between two looks
        if await isInOneToOneCall() { return true }
        if await groupPushRing.isEngaged { return true }
        return await isInGroupCall()
      },
      ringSystem: GroupCallRingSystem(
        report: { [system = callKitSystem] uuid, video in
          (try? await system.reportGroupRing(
            uuid: uuid, hasVideo: video, name: L10n.string(.groupCallTitle))) != nil
        },
        answer: { [system = callKitSystem] in await system.requestAnswer(uuid: $0) },
        end: { [system = callKitSystem] uuid in
          await system.reportEnded(uuid: uuid, reason: .unanswered)
        },
        events: { [events = groupRingEvents.queue] in events.read() }),
      ended: { [unowned self] in session().groupCallRepository.ended.read() },
      peek: { [manager = groupCallManager] in await manager.peek($0) },
      holdPeek: { [manager = groupCallManager] in await manager.holdRoute(of: $0) },
      releasePeek: { [manager = groupCallManager] in await manager.releaseRoute(of: $0) },
      locks: { [state = authenticationStateManager] in state.observeSessionLock() },
      holdSession: holdSession,
      notify: { [notifier = incomingNotifier] in notifier.notifyIncoming($0) },
      clearStray: { [unowned self] in await clearReadChatNotice() },
      isTakenByPush: { [unowned self] callId in
        while await groupPushRing.isTaking(callId) {
          try? await Task.sleep(for: .milliseconds(500))
        }
        return groupRingClaims.isClaimed(callId)
      },
      observed: { [events = groupRingEvents] in events.model = $0 })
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
        makeChannel: { [unowned self] ourDid in
          RatchetGroupCallKeyChannel(service: session().ratchetService, ourDid: ourDid)
        },
        system: CallKitGroupCallSystem(system: callKitSystem),
        isLinked: { [unowned self] in await session().codeRelay.isLinked() },
        leavesTor: { [unowned self] in mediatorRouteRepository.isTorForAll },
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
      let ring = groupRingEvents
      let answer = groupCallAnswer
      Task {
        await controller.setOtherSystemEvents { [unowned self] event in
          await groupPushRing.systemEvent(event)
          switch event {
          case .answer(let uuid): ring.queue.send(.answered(uuid))
          case .end(let uuid):
            ring.queue.send(.ended(uuid))
            await answer.systemEnded(uuid)
            // The end goes out to the group, and the events of the next call do not wait for it
            Task { await manager.systemEnded(uuid) }
          case .mute(let uuid, let muted): await manager.systemMuted(uuid, muted)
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

/// `GroupCallKeyChannel` over the pairwise ratchet sessions of our DID in the group.
struct RatchetGroupCallKeyChannel: GroupCallKeyChannel {
  let service: RatchetService
  let ourDid: String

  func seal(_ plaintext: Data, for memberDid: String) async -> Data? {
    try? await service.encrypt(ourDid: ourDid, peerDid: memberDid, plaintext: plaintext)
  }

  func open(_ ciphertext: Data, from memberDid: String) async -> Data? {
    await service.openLive(ourDid: ourDid, peerDid: memberDid, ciphertext: ciphertext)
  }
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
}

/// CallKit's answers and ends of group rings, from the provider to the ring.
final class GroupRingEvents: Sendable {
  let queue = EventQueue<GroupCallRingSystem.Event>(limit: 8)
  /// The in-app ring that reads them.
  @MainActor weak var model: GroupCallRingModel?
}
