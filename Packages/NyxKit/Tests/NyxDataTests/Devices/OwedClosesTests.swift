import Foundation
import NyxDomain
import NyxFoundation
import NyxPersistence
import NyxProtocol
import Testing
import os

@testable import NyxData

/// `OwedCloses`: the closings of a removed device, on which link they go and when they go again.
@Suite(.timeLimit(.minutes(1)))
struct OwedClosesTests {
  private static let week: Duration = .seconds(9 * 24 * 60 * 60)

  private let storage: TestDatabase
  private let store: ClosingStore
  private let wire = FakeDidCloser()
  private let clock = ManualClock(wallMillis: 1_000_000)
  private let level = OSAllocatedUnfairLock(initialState: false)

  init() throws {
    storage = try TestDatabase()
    store = ClosingStore(database: storage.database)
  }

  private var maximum: Bool {
    get { level.withLock { $0 } }
    nonmutating set { level.withLock { $0 = newValue } }
  }

  private func closes(mailboxes: Set<String> = []) -> OwedCloses {
    owedCloses(
      storage, wire: wire, mailboxes: mailboxes, maximum: { [level] in level.withLock { $0 } },
      clock: clock)
  }

  private func hold(
    _ did: String, via: String = "did:root", account: Bool = false, link: Bool = false
  )
    async throws
  {
    try await store.put(
      DeviceClosingRecord(
        did: did, ownDeviceId: "d1", via: via, sig: FakeCloser.closing(did), account: account,
        link: link))
  }

  @Test("a removal presents every DID of the device with the account last, and again a week later")
  func removal() async throws {
    try await hold("a-account", account: true)
    try await hold("b-chat")
    try await hold("c-link", via: "did:pair", link: true)
    let owed = closes()

    // Nothing goes while the device is on the account
    await owed.run()
    #expect(wire.frames.isEmpty)

    try await owed.owe(ownDeviceId: "d1")
    await owed.run()
    await owed.run()
    #expect(wire.frames == [.init(dids: ["b-chat", "c-link", "a-account"], mailbox: nil)])

    clock.advance(by: Self.week)
    await owed.run()
    #expect(wire.presented.count == 6)
  }

  /// The mediator's answer, and the seconds before and at which the closing goes again; a first
  /// wait below zero says the next pass takes it.
  private static let waits: [(CloseAnswer, Int, Int)] = [
    (.answered([.invalid], retryAfterSeconds: nil), 4 * 86_400, 9 * 86_400),
    (.answered([.later], retryAfterSeconds: 120), 119, 120),
    (.rateLimited(retryAfterSeconds: nil), 3_599, 3_600),
    (.unavailable(retryAfterSeconds: nil), 59, 60),
    // Nothing is known to have been done: the next connect takes it
    (.notTaken, -1, 0),
    // A wait of the server's that no clock can count is cut short
    (.rateLimited(retryAfterSeconds: Int64.max), 4 * 86_400, 9 * 86_400),
  ]

  @Test("what the mediator did with a closing decides when it goes again", arguments: waits)
  func again(answer: CloseAnswer, notYet: Int, then: Int) async throws {
    try await hold("b-chat")
    let owed = closes()
    try await owed.owe(ownDeviceId: "d1")
    wire.answer(answer)
    await owed.run()

    if notYet >= 0 {
      clock.advance(by: .seconds(notYet))
      await owed.run()
      #expect(wire.frames.count == 1)
    }
    clock.advance(by: .seconds(then - max(notYet, 0)))
    await owed.run()
    #expect(wire.frames.count == 2)
  }

  @Test("a frame the store could not take twice is halved")
  func halved() async throws {
    for did in ["a", "b", "c", "d"] { try await hold(did) }
    let owed = closes()
    try await owed.owe(ownDeviceId: "d1")
    wire.answer(
      .unavailable(retryAfterSeconds: 1), .unavailable(retryAfterSeconds: 1))

    for _ in 0..<3 {
      await owed.run()
      clock.advance(by: .seconds(1))
    }

    #expect(wire.frames.map(\.dids.count) == [4, 4, 2, 2])
  }

  @Test("below Maximum a DID on a mailbox is owed, and the account DID waits for it")
  func mailboxBelowMaximum() async throws {
    try await hold("a-account", account: true)
    try await hold("b-chat", via: "did:mailbox")
    try await hold("c-other")
    let owed = closes(mailboxes: ["did:mailbox"])
    try await owed.owe(ownDeviceId: "d1")

    await owed.run()
    #expect(wire.frames == [.init(dids: ["c-other"], mailbox: nil)])
    #expect(try await owed.dueMailboxes() == ["did:mailbox"])

    await owed.run(onLink: "did:mailbox")
    await owed.run()
    #expect(
      wire.frames.dropFirst() == [
        .init(dids: ["b-chat"], mailbox: "did:mailbox"), .init(dids: ["a-account"], mailbox: nil),
      ])
  }

  @Test("below Maximum the closing of a link pair that is a mailbox goes on the main connection")
  func linkMailbox() async throws {
    try await hold("c-link", via: "did:pair", link: true)
    let owed = closes(mailboxes: ["did:pair"])
    try await owed.owe(ownDeviceId: "d1")

    await owed.run()

    #expect(wire.frames == [.init(dids: ["c-link"], mailbox: nil)])
  }

  @Test("at Maximum a closing on a mailbox goes only once the person chose to cut at once")
  func maximumHeldBack() async throws {
    maximum = true
    try await hold("a-account", account: true)
    try await hold("b-chat", via: "did:mailbox")
    try await hold("c-other")
    let owed = closes(mailboxes: ["did:mailbox"])
    try await owed.owe(ownDeviceId: "d1")

    // What needs no mailbox goes, and the account DID does not wait for the rest
    await owed.run()
    await owed.run(onLink: "did:mailbox")
    #expect(wire.frames == [.init(dids: ["c-other", "a-account"], mailbox: nil)])
    #expect(try await owed.dueMailboxes().isEmpty)

    try await owed.owe(ownDeviceId: "d1", atOnce: true)
    await owed.run()
    #expect(wire.frames.count == 1)
    await owed.run(onLink: "did:mailbox")
    #expect(wire.frames.last == .init(dids: ["b-chat"], mailbox: "did:mailbox"))
  }

  @Test(
    "at Maximum the account DID goes only for a device with a DID on the main connection",
    arguments: [false, true])
  func accountAtMaximum(linkedBelow: Bool) async throws {
    maximum = true
    try await hold("a-account", account: true)
    try await hold("b-chat", via: "did:mailbox")
    try await hold("c-link", via: "did:pair", link: true)
    if linkedBelow { try await hold("d-older") }
    let owed = closes(mailboxes: ["did:mailbox", "did:pair"])
    try await owed.owe(ownDeviceId: "d1", atOnce: true)

    await owed.run(onLink: "did:mailbox")
    await owed.run(onLink: "did:pair")
    await owed.run()

    let onMain: [FakeDidCloser.Frame] =
      linkedBelow ? [.init(dids: ["d-older", "a-account"], mailbox: nil)] : []
    #expect(
      wire.frames
        == [
          .init(dids: ["b-chat"], mailbox: "did:mailbox"),
          .init(dids: ["c-link"], mailbox: "did:pair"),
        ] + onMain)
    // What went on the link is what the device wipes on, with or without the account's closing
    let erased = OSAllocatedUnfairLock(initialState: false)
    await LeaveWhenClosed(closer: FakeCloser()) { erased.withLock { $0 = true } }
      .take(did: "c-link", closing: FakeCloser.closing(wire.frames[1].dids[0]))
    #expect(erased.withLock { $0 })
  }

  @Test("at Maximum an account DID that was put off still goes once the others were taken")
  func accountPutOff() async throws {
    maximum = true
    try await hold("a-account", account: true)
    try await hold("b-older")
    try await closes().owe(ownDeviceId: "d1", atOnce: true)
    wire.answer(.answered([.ok, .later], retryAfterSeconds: 120))
    await closes().run()

    clock.advance(by: .seconds(120))
    // Another process: nothing is kept but what is stored
    await closes().run()

    #expect(wire.frames.map(\.dids) == [["b-older", "a-account"], ["a-account"]])
  }

  @Test("what waited at Maximum is owed once the level is lowered")
  func loweredLevel() async throws {
    maximum = true
    try await hold("b-chat", via: "did:mailbox")
    let owed = closes(mailboxes: ["did:mailbox"])
    try await owed.owe(ownDeviceId: "d1")

    maximum = false
    await owed.run(onLink: "did:mailbox")

    #expect(wire.frames == [.init(dids: ["b-chat"], mailbox: "did:mailbox")])
  }

  @Test("the closing on a deleted chat's mailbox is not due, and the account does not wait for it")
  func closedMailbox() async throws {
    try await hold("a-account", account: true)
    try await hold("b-chat", via: "did:mailbox")
    try await hold("c-other")
    let owed = owedCloses(
      storage, wire: wire, mailboxes: ["did:mailbox"], closed: ["did:mailbox"], clock: clock)
    try await owed.owe(ownDeviceId: "d1")

    await owed.run()

    #expect(wire.frames == [.init(dids: ["c-other", "a-account"], mailbox: nil)])
    #expect(try await owed.dueMailboxes().isEmpty)
  }

  private static let refusals: [CloseAnswer] = [
    .rateLimited(retryAfterSeconds: 20),
    .unavailable(retryAfterSeconds: 20),
    .answered([.later], retryAfterSeconds: 20),
  ]

  @Test(
    "a held closing the mediator did not take stays held, and goes at Maximum only by choice",
    arguments: refusals)
  func refusedStaysHeld(answer: CloseAnswer) async throws {
    maximum = true
    try await hold("b-chat", via: "did:mailbox")
    let owed = closes(mailboxes: ["did:mailbox"])
    try await owed.owe(ownDeviceId: "d1")
    maximum = false
    wire.answer(answer)
    await owed.run(onLink: "did:mailbox")
    await owed.run(onLink: "did:mailbox")
    // Not again before the server's time
    #expect(wire.frames.count == 1)
    #expect(try await owed.dueMailboxes().isEmpty)

    maximum = true
    clock.advance(by: .seconds(20))
    await owed.run(onLink: "did:mailbox")
    #expect(wire.frames.count == 1)
    #expect(try await store.closingsOfOwingDevices().map(\.owedAt) == [OwedCloses.heldBack])

    try await owed.hurry()
    await owed.run(onLink: "did:mailbox")
    #expect(wire.frames.count == 2)
  }

  @Test("a removed device said lost afterwards has what is held for it presented")
  func hurried() async throws {
    maximum = true
    try await hold("b-chat", via: "did:mailbox")
    let owed = closes(mailboxes: ["did:mailbox"])
    try await owed.owe(ownDeviceId: "d1")
    await owed.run(onLink: "did:mailbox")
    #expect(wire.frames.isEmpty)

    try await owed.hurry()

    #expect(try await owed.dueMailboxes() == ["did:mailbox"])
    await owed.run(onLink: "did:mailbox")
    #expect(wire.frames == [.init(dids: ["b-chat"], mailbox: "did:mailbox")])
  }

  @Test("a level that was lower for a while leaves nothing due at Maximum")
  func dippedLevel() async throws {
    maximum = true
    try await hold("b-chat", via: "did:mailbox")
    let owed = closes(mailboxes: ["did:mailbox"])
    try await owed.owe(ownDeviceId: "d1")

    // The pass of a main connection, which does not carry this one
    maximum = false
    await owed.run()
    maximum = true
    await owed.run(onLink: "did:mailbox")

    #expect(wire.frames.isEmpty)
    #expect(try await owed.dueMailboxes().isEmpty)
    #expect(try await store.closings(ownDeviceId: "d1").map(\.owedAt) == [OwedCloses.heldBack])
  }

  @Test("a device removed below Maximum is not closed on a mailbox at Maximum without the choice")
  func raisedLevel() async throws {
    try await hold("a-account", account: true)
    try await hold("b-chat", via: "did:mailbox")
    try await hold("c-other")
    let owed = closes(mailboxes: ["did:mailbox"])
    try await owed.owe(ownDeviceId: "d1")

    maximum = true
    await owed.run()
    await owed.run(onLink: "did:mailbox")

    #expect(wire.frames == [.init(dids: ["c-other", "a-account"], mailbox: nil)])
    #expect(try await owed.dueMailboxes().isEmpty)
  }
}
