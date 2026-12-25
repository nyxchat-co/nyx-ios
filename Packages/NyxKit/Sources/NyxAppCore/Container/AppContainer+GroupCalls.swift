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

  /// The facade of the screens over the manager.
  public var groupCallsService: any GroupCallsFacade {
    single {
      GroupCallsService(
        manager: groupCallManager,
        store: { SessionGroupCallStore(store: { [unowned self] in session().groupCallStore }) },
        offered: { [unowned self] in groupCallGate.isOffered },
        nowMs: { Int64(Date().timeIntervalSince1970 * 1000) },
        microphone: { [unowned self] in await callMicrophone.allows() })
    }
  }

  /// CallKit's answer and end of a group ring, which arrive among the provider's events the
  /// one-to-one call does not own.
  var groupRingEvents: GroupRingEvents { single { GroupRingEvents() } }

  /// The calls that rang on this phone, so the in-app ring and a push's ring never both ring one.
  var groupRingClaims: GroupRingClaims { single { GroupRingClaims() } }

  /// Answers of a push's ring that wait for the IP warning, from the push ring to the in-app ring.
  var groupRingWarnings: GroupRingWarnings { single { GroupRingWarnings() } }

  /// The ring of a group call that a VoIP push woke the phone for (`docs/protocols/group-calls.md`,
  /// "Ring wake").
  var groupPushRing: GroupPushRing {
    single {
      let ring = GroupPushRing(
        ports: GroupPushRing.Ports(
          takeRing: { [controller = callController] in await controller.takeGenericRing() },
          call: { [unowned self] in try? await session().groupCallStore.call(callId: $0) },
          chat: { [unowned self] id in
            guard let chat = try? await session().messageRepository.getConversationById(id)
            else { return nil }
            return (chat.isMuted || chat.isHidden, chat.participants.count)
          },
          rootOf: { [unowned self] did in
            (try? await session().ratchetService.rootOf(did)) ?? did
          },
          busy: { [unowned self] in await groupCallManager.isInCall },
          claims: groupRingClaims,
          ring: { [system = callKitSystem] uuid, video in
            system.reportGroupRing(
              uuid: uuid, updatedTo: L10n.string(.groupCallTitle), hasVideo: video)
          },
          end: { [system = callKitSystem] uuid, reason in
            await system.reportEnded(uuid: uuid, reason: reason)
          },
          join: { [unowned self] callId in
            await groupCallsService.join(callId: callId, warned: false)
          },
          askIpWarning: { [warnings = groupRingWarnings] callId in
            warnings.continuation.yield(
              GroupCallIpWarning(callId: callId, at: Int64(Date().timeIntervalSince1970 * 1000)))
          },
          peek: { [unowned self] in await groupCallManager.peek($0) },
          holdRoute: { [unowned self] in await groupCallManager.holdRoute(of: $0) },
          releaseRoute: { [unowned self] in await groupCallManager.releaseRoute(of: $0) },
          nowMs: { Int64(Date().timeIntervalSince1970 * 1000) }))
      Task { [authenticationStateManager] in
        var wasLocked = false
        for await locked in authenticationStateManager.observeIsLocked() {
          if locked, !wasLocked { await ring.appLocked() }
          wasLocked = locked
        }
      }
      return ring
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
      incoming: session().groupCallRepository.incoming, facade: groupCallsService,
      groupName: { [unowned self] in await groupName($0) },
      isForeground: { UIApplication.shared.applicationState == .active },
      claim: { [claims = groupRingClaims] in claims.claim($0) },
      inCall: { [manager = groupCallManager, calls = callController] in
        if await manager.isInCall { return true }
        let phase = await calls.state.phase
        return phase != .idle && phase != .ended
      },
      ringSystem: GroupCallRingSystem(
        report: { [system = callKitSystem] uuid, video in
          (try? await system.reportGroupRing(
            uuid: uuid, hasVideo: video, name: L10n.string(.groupCallTitle))) != nil
        },
        end: { [system = callKitSystem] uuid in
          await system.reportEnded(uuid: uuid, reason: .unanswered)
        },
        events: groupRingEvents.stream),
      ended: session().groupCallRepository.ended,
      peek: { [manager = groupCallManager] in await manager.peek($0) },
      holdPeek: { [manager = groupCallManager] in await manager.holdRoute(of: $0) },
      releasePeek: { [manager = groupCallManager] in await manager.releaseRoute(of: $0) },
      locked: authenticationStateManager.observeIsLocked(),
      pushWarnings: groupRingWarnings.stream)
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
        leavesTor: { [unowned self] in mediatorRouteRepository.isTorForAll })
      Task { [routes = mediatorRouteRepository] in
        for await _ in routes.torForAll() { await manager.routeChanged() }
      }
      let controller = callController
      let ring = groupRingEvents
      Task {
        await controller.setOtherSystemEvents { [unowned self] event in
          await groupPushRing.systemEvent(event)
          switch event {
          case .answer(let uuid): ring.continuation.yield(.answered(uuid))
          case .end(let uuid):
            ring.continuation.yield(.ended(uuid))
            await manager.systemEnded(uuid)
          case .mute(let uuid, let muted): await manager.systemMuted(uuid, muted)
          case .reset: await manager.hangUp()
          default: break
          }
        }
      }
      return manager
    }
  }
}

/// `GroupCallSystem` on the app's one CallKit provider: an outgoing call with the generic handle.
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

/// The one stream of the push ring's Answers that wait for the IP warning.
final class GroupRingWarnings: Sendable {
  let stream: AsyncStream<GroupCallIpWarning>
  let continuation: AsyncStream<GroupCallIpWarning>.Continuation

  init() {
    (stream, continuation) = AsyncStream.makeStream(
      of: GroupCallIpWarning.self, bufferingPolicy: .bufferingNewest(1))
  }
}

/// The one stream of CallKit's answers and ends of group rings, from the provider to the ring.
final class GroupRingEvents: Sendable {
  let stream: AsyncStream<GroupCallRingSystem.Event>
  let continuation: AsyncStream<GroupCallRingSystem.Event>.Continuation

  init() {
    (stream, continuation) = AsyncStream.makeStream(of: GroupCallRingSystem.Event.self)
  }
}
