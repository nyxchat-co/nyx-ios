import NyxFoundation
import NyxLogicTestSupport
import Testing
import os

@testable import NyxDomain

/// Which groups an account delete hands to a next admin, and to whom: nyx-android's
/// `HandOverGroupsUseCaseTest`.
@Suite(.timeLimit(.minutes(1)))
struct HandOverGroupsUseCaseTests {
  private struct World: Sendable {
    var maximum = false
    var main = true
    var moving: Set<String> = []
    var owed: [String: (from: String, answers: Replies<GroupFanOutResult>)] = [:]
    var navia: [String: Bool?] = [:]
  }

  private static let sent = GroupFanOutResult(sent: 1, queued: 0)
  private static let unsent = GroupFanOutResult(sent: 0, queued: 1)

  private let messages = FakeMessageRepository()
  private let groups = FakeGroupRepository()
  private let mailboxes = FakeMailboxRegistry()
  private let clock = TestClock()
  private let world = OSAllocatedUnfairLock(uncheckedState: World())

  private func useCase(onLook: @escaping @Sendable (String) -> Void = { _ in })
    -> HandOverGroupsUseCase
  {
    let world = world
    return HandOverGroupsUseCase(
      messages: messages, groups: groups, mailboxes: mailboxes,
      mailboxVerdict: { did in world.withLock { $0.navia[did] ?? false } },
      isMaximum: { world.withLock { $0.maximum } }, isMain: { world.withLock { $0.main } },
      ownMoveEnds: { id in
        onLook(id)
        return world.withLock { $0.moving.contains(id) } ? ["did:old", "did:new"] : []
      },
      sleeper: clock)
  }

  /// The chats of the account, each group with us speaking in it as `did:us-<id>` and `admins`
  /// saying who administers it.
  private func givenGroups(
    _ ids: [String], admins: [String: GroupAdmin], closed: Set<String> = [],
    owing: [String: (from: String, answers: [GroupFanOutResult])] = [:]
  ) {
    let conversations = ids.map { id in
      Self.group(id, status: closed.contains(id) ? .closed : .active)
    }
    for (id, owed) in owing {
      let answers = Replies(owed.answers[0], then: Array(owed.answers.dropFirst()))
      world.withLock { $0.owed[id] = (owed.from, answers) }
    }
    let pending = owing.keys.sorted()
    let world = world
    messages.stub { $0.getConversationsIncludingHidden = { TestStreams.of(conversations) } }
    groups.stub {
      $0.observeGroupAdmin = { id in TestStreams.of(admins[id] ?? GroupAdmin()) }
      $0.getGroupMembers = { _ in
        TestStreams.of([
          GroupMember(name: "Bob", groupDid: "did:b"), GroupMember(name: "Caca", groupDid: "did:c"),
        ])
      }
      $0.getOurGroupDid = { id in id == "unknown" ? nil : "did:us-\(id)" }
      $0.leaveGroup = { _ in .success(GroupFanOutResult(sent: 1, queued: 0)) }
      $0.getGroupsWithPendingLeave = { pending }
      $0.getPendingLeaveDids = { id in world.withLock { $0.owed[id].map { [$0.from] } ?? [] } }
      $0.resendPendingLeave = { id in
        .success(
          world.withLock { $0.owed[id]?.answers.next() } ?? GroupFanOutResult(sent: 0, queued: 0))
      }
    }
  }

  private static func group(
    _ id: String, status: ConversationStatus = .active, hidden: Bool = false
  ) -> Conversation {
    Conversation(
      id: id, name: "Group \(id)", participants: [], lastMessage: nil, unreadCount: 0,
      isPinned: false, createdAt: 0, updatedAt: 0, type: .group, status: status, avatarUrl: nil,
      isHidden: hidden)
  }

  private var left: [String] {
    groups.calls.compactMap {
      if case .handGroupTo(let id, let successor) = $0 { "\(id) to \(successor)" } else { nil }
    }
  }

  private func resends(_ id: String) -> Int {
    groups.calls.count { $0 == .resendPendingLeave(groupId: id) }
  }

  @Test(
    "names the longest standing member who can, and nobody where none can or the group may not speak"
  )
  func plans() async throws {
    let ids = ["able", "none", "mailbox", "moving", "unknown", "theirs", "alone", "closed"]
    var admins = Dictionary(
      uniqueKeysWithValues: ids.map { ($0, GroupAdmin(isUs: true, successors: ["did:b"])) })
    admins["able"] = GroupAdmin(isUs: true, successors: ["did:c", "did:b"])
    admins["none"] = GroupAdmin(isUs: true, unable: ["did:b"])
    admins["theirs"] = GroupAdmin(successors: ["did:b"])
    admins["alone"] = GroupAdmin(isUs: true)
    givenGroups(ids, admins: admins, closed: ["closed"])
    mailboxes.dids = ["did:us-mailbox"]
    world.withLock { $0.moving = ["moving"] }

    let planned = try await useCase().plan()

    #expect(planned.map(\.groupId) == ["able", "none", "mailbox", "moving", "unknown"])
    #expect(planned.map(\.successor) == ["did:c", nil, nil, nil, nil])
    #expect(planned.map(\.successorName) == ["Caca", nil, nil, nil, nil])
    #expect(planned.map(\.name).first == "Group able")
  }

  @Test("hands nothing over and sends no owed leave at Maximum or on a linked device")
  func handsNothingOver() async throws {
    givenGroups(
      ["g"], admins: ["g": GroupAdmin(isUs: true, successors: ["did:b"])],
      owing: ["owed": ("did:us-owed", [Self.sent])])
    let planned = try await useCase().plan()
    #expect(planned.map(\.successor) == ["did:b"])

    for (maximum, main) in [(true, true), (false, false)] {
      world.withLock {
        $0.maximum = maximum
        $0.main = main
      }
      try await useCase()(planned)
      #expect(try await useCase().plan().isEmpty)
      #expect(await useCase().applies() == false)
    }

    #expect(left.isEmpty)
    #expect(resends("owed") == 0)
  }

  @Test(
    "leaves only a group with a successor, and waits for the frames that are due but not for those held"
  )
  func leavesAndWaits() async throws {
    let held = GroupFanOutResult(sent: 1, queued: 1, held: 1)
    givenGroups(
      ["g", "none"],
      admins: [
        "g": GroupAdmin(isUs: true, successors: ["did:b"]),
        "none": GroupAdmin(isUs: true, unable: ["did:b"]),
      ],
      owing: [
        "held": ("did:us-held", [held]), "queued": ("did:us-queued", [Self.unsent, Self.sent]),
      ])
    let useCase = useCase()
    let planned = try await useCase.plan()

    let handing = Task { try await useCase(planned) }
    #expect(await clock.waitForSleepers(1))
    clock.advance(by: HandOverGroupsUseCase.resendWait)
    try await handing.value

    #expect(left == ["g to did:b"])
    #expect(resends("held") == 1)
    #expect(resends("queued") == 2)
  }

  @Test("a try after a failed one waits for the leaves the first one queued, though it plans none")
  func waitsForAnEarlierTry() async throws {
    givenGroups(
      ["g"], admins: [:], closed: ["g"],
      owing: ["g": ("did:us-g", [Self.unsent, Self.unsent, Self.sent])])
    let useCase = useCase()
    let planned = try await useCase.plan()
    #expect(planned.isEmpty)

    let handing = Task { try await useCase(planned) }
    for tries in 1...2 {
      #expect(await clock.waitForSleepers(1))
      #expect(resends("g") == tries)
      clock.advance(by: HandOverGroupsUseCase.resendWait)
    }
    try await handing.value

    #expect(resends("g") == 3)
  }

  @Test("a group that went onto a mailbox or began to move after the plan sends nothing")
  func looksAgainBeforeAFrame() async throws {
    let ids = ["a", "moving", "mailbox"]
    givenGroups(
      ids,
      admins: Dictionary(
        uniqueKeysWithValues: ids.map { ($0, GroupAdmin(isUs: true, successors: ["did:b"])) }),
      owing: [
        "owed-moving": ("did:us-owed", [Self.sent]),
        "owed-mailbox": ("did:us-owed-box", [Self.sent]),
      ])
    let useCase = useCase()
    let planned = try await useCase.plan()
    world.withLock { $0.moving = ["moving", "owed-moving"] }
    mailboxes.dids = ["did:us-mailbox", "did:us-owed-box"]

    try await useCase(planned)

    #expect(left == ["a to did:b"])
    #expect(resends("owed-moving") == 0)
    #expect(resends("owed-mailbox") == 0)
  }

  @Test("a DID that Navia knows as a mailbox, or cannot answer for, speaks for no group")
  func asksNaviaToo() async throws {
    let ids = ["a", "restored", "unreadable"]
    givenGroups(
      ids,
      admins: Dictionary(
        uniqueKeysWithValues: ids.map { ($0, GroupAdmin(isUs: true, successors: ["did:b"])) }),
      owing: ["owed": ("did:us-owed", [Self.sent])])
    world.withLock {
      $0.navia = [
        "did:us-restored": true, "did:us-unreadable": nil, "did:us-owed": true,
      ]
    }
    let useCase = useCase()

    let planned = try await useCase.plan()
    try await useCase(planned)

    #expect(planned.map(\.successor) == ["did:b", nil, nil])
    #expect(left == ["a to did:b"])
    #expect(resends("owed") == 0)
  }

  @Test("no further group is left once the delete has given up")
  func stopsAtACancel() async throws {
    let admin = GroupAdmin(isUs: true, successors: ["did:b"])
    givenGroups(["first", "second"], admins: ["first": admin, "second": admin])
    let planned = try await useCase().plan()
    let running = OSAllocatedUnfairLock<Task<Void, any Error>?>(initialState: nil)
    let gate = TestGate()
    // The delete gives up while the second group is looked at
    let useCase = useCase(onLook: { id in
      if id == "second" { running.withLock { $0?.cancel() } }
    })

    let handing = Task {
      try await gate.wait()
      try await useCase(planned)
    }
    running.withLock { $0 = handing }
    gate.open()

    await #expect(throws: CancellationError.self) { try await handing.value }
    #expect(left == ["first to did:b"])
  }
}
