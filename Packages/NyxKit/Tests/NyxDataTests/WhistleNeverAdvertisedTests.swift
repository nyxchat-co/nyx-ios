import Foundation
import NyxDomain
import NyxFoundation
import NyxNetwork
import NyxPersistence
import NyxProtocol
import NyxTestSupport
import Testing

@testable import NyxData

/// A whistle DID is never advertised (`docs/protocols/push.md`, "When the mediator wakes",
/// `docs/protocols/whistles.md`, "Transport: one socket over Tor per whistle", "Onion transport"):
/// advertising it over the authenticated socket would map it to this device's account at the
/// mediator. The re-advertise pass lists the DIDs of invites, direct conversations and groups, and
/// every whistle row, in every status and muted or not, is none of them. Replaces nyx-android's
/// `WhistleAdvertiseRegressionTest`, which held the clearnet whistle class.
///
/// The pass is the real one, over a real database, the real routing repository, writer and control
/// plane, on every combination of listed features and of the privacy level; each
/// advertise the mediator would receive is checked.
@Suite(.timeLimit(.minutes(1)))
struct WhistleNeverAdvertisedTests {
  static let whistleDID = "did:peer:2.Ez6LSwhistleDid"
  static let threadDID = "did:peer:2.Ez6LSthreadDid"
  static let chatDID = "did:peer:2.Ez6LSchatDid"
  static let peerDID = "did:peer:2.Ez6LSpeerDid"
  static let mediatorDID = "did:peer:2.EzMediatorDid"
  static let nonce = "nxOV5L-Q5IU1RQVVwZqaVg"
  static let connectionID = 3
  static let now: Int64 = 1_700_000_000_000

  @Test("no pass advertises a whistle DID, whatever the whistle's status, mute or the features")
  func noPassAdvertisesAWhistleDid() async throws {
    let storage = try TestDatabase()
    let correlator = ControlCorrelator()
    let mediator = FakeMediator(correlator: correlator)
    let push = FakePushAllowance()
    let advertiser = MediatorAuthAdvertiser(
      controlClient: controlClient(
        correlator: correlator, mediator: mediator, mediatorDID: Self.mediatorDID),
      ringAuthority: FakeCallRingAuthority(),
      attributes: {
        ReceiveDidAttributesReader(
          conversationStore: storage.conversations, groupMemberStore: storage.groupMembers,
          now: { Self.now })
      },
      pushAllowed: push.read)
    let routing = MediatorRoutingRepositoryImpl(
      conversationStore: storage.conversations, groupMemberStore: storage.groupMembers,
      endedMemberships: EndedGroupMembershipStore(database: storage.database),
      mediatorAuthAdvertiser: advertiser, clock: ManualClock(wallMillis: Self.now))
    let pass = ReadvertiseReceiveDidsUseCase(
      inviteRepository: FakeInviteRepository(), mediatorRoutingRepository: routing,
      webSocketRepository: FakeWebSocketRepository(),
      pushRegistration: FakePushRegistrationRepository(),
      mailboxRegistry: FakeMailboxRegistry())
    try await storage.conversations.insertConversation(chat())
    let featureSets: [Set<MediatorFeature>] = [
      [], [.push], Set(MediatorFeature.allCases),
    ]
    var advertised = 0

    for features in featureSets {
      correlator.onAuthenticated(
        connectionID: Self.connectionID,
        session: MediatorSession(nonce: Self.nonce, features: features))
      for status in ConversationStatus.allCases {
        for muted in [false, true] {
          try await storage.conversations.insertConversation(whistle(status, muted: muted))
          for on in [true, false] {
            push.allowed = on
            let before = mediator.plaintexts.count
            _ = try await pass()
            let frames = mediator.plaintexts.dropFirst(before)
            advertised += frames.count
            for frame in frames {
              let sample =
                "features=\(features.map(\.rawValue).sorted()) status=\(status) muted=\(muted) "
                + "on=\(on)"
              #expect(frame.optString("from") != Self.whistleDID, "\(sample)")
              #expect(!frame.compactText.contains(Self.whistleDID), "\(sample)")
              #expect(!frame.compactText.contains(Self.threadDID), "\(sample)")
            }
          }
        }
      }
    }
    #expect(advertised > 10, "expected the chat to be advertised, got \(advertised)")
  }

  private func chat() -> ConversationRecord {
    conversationRecord(
      id: "chat-1", type: .direct, status: .active,
      participants: [
        participant(Self.peerDID, "Sara", isCurrentUser: false),
        participant(Self.chatDID, "Me", isCurrentUser: true),
      ])
  }

  private func whistle(_ status: ConversationStatus, muted: Bool) -> ConversationRecord {
    conversationRecord(
      id: "whistle-1", type: .whistle, status: status, name: "Org",
      participants: [
        participant(Self.whistleDID, "Me", isCurrentUser: true),
        participant(Self.threadDID, "Org", isCurrentUser: false),
      ], isMuted: muted)
  }
}
