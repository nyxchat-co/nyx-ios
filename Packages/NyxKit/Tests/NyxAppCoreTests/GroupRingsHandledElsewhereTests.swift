import Foundation
import NyxCall
import NyxCallProtocol
import NyxData
import NyxDomain
import NyxGroupCall
import NyxProtocol
import Testing
import os

@testable import NyxAppCore

/// A group call turned down or joined on one device of the person: what this one tells the others,
/// and what their word does to its rings and notices.
@Suite(.timeLimit(.minutes(1)))
struct GroupRingsHandledElsewhereTests {
  private static let now: Int64 = 100_000
  private static let member = "did:peer:2.EzMember"
  private static let callId = "call-1"
  private static let uuid = UUID()

  private final class Record: Sendable {
    let lines = OSAllocatedUnfairLock<[String]>(initialState: [])
    func add(_ line: String) { lines.withLock { $0.append(line) } }
    var all: [String] { lines.withLock { $0 } }
    var told: [String] { all.filter { $0.hasPrefix("tell") } }
  }

  /// Waits until `condition` holds, as a word is told on a task of its own.
  private func eventually(_ condition: () -> Bool) async -> Bool {
    for _ in 0..<200 {
      if condition() { return true }
      try? await Task.sleep(for: .milliseconds(10))
    }
    return false
  }

  private static func call(_ id: String = callId, own: Bool = false) -> GroupCall {
    GroupCall(
      callId: id, groupId: "g1", starterDid: member,
      secret: GroupCallSecret(bytes: Data(repeating: 7, count: 32)), video: false,
      startedAt: now - 2_000, endedAt: nil, own: own)
  }

  private static func start(_ id: String = callId) -> IncomingGroupCall {
    IncomingGroupCall(
      call: call(id), memberCount: 3, silenced: false, receivedAt: now - 2_000,
      notice: .chat)
  }

  private var delivery: GroupRingDelivery {
    GroupRingDelivery(
      groupId: "g1", callId: Self.callId, from: Self.member, to: "did:peer:2.EzUs", ageMs: 1_000,
      ringID: "a0a1a2a3a4a5a6a7")
  }

  /// Rings with a session that holds the call, own when `own`. `generic` is the ring a push woke.
  private func rings(
    _ record: Record, own: Bool = false,
    generic: CallController.GenericRing? = nil,
    onWait: (@Sendable (GroupRings) async -> Void)? = nil
  ) -> GroupRings {
    let box = OSAllocatedUnfairLock<GroupRings?>(initialState: nil)
    let waited = OSAllocatedUnfairLock(initialState: false)
    let rings = GroupRings(
      ports: .fake(
        takeRing: { _, onlyAnswered in
          onlyAnswered && generic?.answered != true ? nil : generic
        },
        call: { id in
          if let onWait, !waited.withLock({ $0 }), let rings = box.withLock({ $0 }) {
            waited.withLock { $0 = true }
            await onWait(rings)
          }
          return Self.call(id, own: own)
        },
        show: { _, _ in record.add("show") },
        end: { _, reason in record.add("end \(reason)") },
        answered: { _, _ in record.add("answered") },
        notify: { record.add("notify \($0)") },
        notifyMissed: { record.add("missed \($0)") },
        withdrawMissed: { record.add("withdraw \($0)") },
        tell: { word, groupId, ageMs in
          record.add("tell \(word.how.rawValue) \(word.callId) \(groupId) \(ageMs)")
        }))
    box.withLock { $0 = rings }
    return rings
  }

  @Test("Not now and the system's End each tell one decline, a system's own end none")
  func declineIsTold() async {
    for source in [nil, CallSystemEndSource.unattributed, .system] {
      let record = Record()
      let uuid = OSAllocatedUnfairLock<UUID?>(initialState: nil)
      let rings = GroupRings(
        ports: .fake(
          report: { reported, _ in
            uuid.withLock { $0 = reported }
            return true
          },
          tell: { word, groupId, ageMs in
            record.add("tell \(word.how.rawValue) \(word.callId) \(groupId) \(ageMs)")
          }))
      await rings.started(Self.start())

      if let source, let system = uuid.withLock({ $0 }) {
        await rings.systemEvent(.end(system, source))
      } else {
        await rings.dismiss(Self.callId)
      }

      let expected = source == .system ? [] : ["tell declined call-1 g1 2000"]
      #expect(await eventually { record.told == expected }, "\(String(describing: source))")
      await rings.forget()
    }
  }

  @Test("a decline during the wait for the start is told with the age of its ring")
  func declinedWhileWaiting() async {
    let record = Record()
    let rings = rings(
      record, generic: .init(uuid: Self.uuid, answered: false),
      onWait: { await $0.systemEvent(.end(Self.uuid, .unattributed)) })

    await rings.received(delivery)

    #expect(await eventually { record.told == ["tell declined call-1 g1 1000"] })
  }

  @Test("a join is told once however often the call's state comes, a call we started never")
  func joinIsTold() async {
    let record = Record()
    let joined = rings(record)
    await joined.joined(Self.callId)
    await joined.joined(Self.callId)
    #expect(await eventually { !record.told.isEmpty })
    try? await Task.sleep(for: .milliseconds(50))
    #expect(record.told == ["tell joined call-1 g1 2000"])

    let ownRecord = Record()
    await rings(ownRecord, own: true).joined(Self.callId)
    try? await Task.sleep(for: .milliseconds(50))
    #expect(ownRecord.told.isEmpty)
  }

  @Test(
    "the ring ends as handled elsewhere, with no notice and nothing told back",
    arguments: [CallHandledBody.How.joined, .declined])
  func stopsTheRing(how: CallHandledBody.How) async {
    let record = Record()
    let rings = rings(record)
    await rings.started(Self.start())

    await rings.handledElsewhere(Self.callId, groupId: "g1", how)

    #expect(await rings.currentOffer == nil)
    #expect(
      record.all == [
        how == .joined ? "end answeredElsewhere" : "end declinedElsewhere", "withdraw call-1",
      ])
    await rings.forget()
  }

  @Test("the call we are in is left alone by a word that comes for it")
  func engaged() async {
    let record = Record()
    let rings = rings(record)
    await rings.joined(Self.callId)

    await rings.handledElsewhere(Self.callId, groupId: "g1", .declined)

    #expect(await eventually { !record.all.isEmpty })
    try? await Task.sleep(for: .milliseconds(50))
    #expect(record.all == ["tell joined call-1 g1 2000"])
  }

  @Test("heard before its start, the call neither rings nor notifies")
  func beforeItsStart() async {
    let record = Record()
    let rings = rings(record)

    await rings.handledElsewhere(Self.callId, groupId: "g1", .declined)
    await rings.started(Self.start())
    // A start that would only have notified, one too old to ring
    await rings.started(
      IncomingGroupCall(
        call: Self.call(), memberCount: 3, silenced: false, receivedAt: 0, notice: .chat))

    #expect(await rings.currentOffer == nil)
    try? await Task.sleep(for: .milliseconds(50))
    #expect(record.all == ["withdraw call-1"])
  }

  @Test("heard before the gcall-ring is read, its generic ring is not taken over to ring")
  func beforeItsRing() async {
    let record = Record()
    let rings = rings(record, generic: .init(uuid: Self.uuid, answered: false))

    await rings.handledElsewhere(Self.callId, groupId: "g1", .joined)
    await rings.received(delivery)

    #expect(record.all == ["withdraw call-1"])
  }

  @Test("heard during the wait for the start, the wait ends, unless the person answered here")
  func duringTheWait() async {
    for answered in [false, true] {
      let record = Record()
      let rings = rings(
        record, generic: .init(uuid: Self.uuid, answered: answered),
        onWait: { await $0.handledElsewhere(Self.callId, groupId: "g1", .declined) })

      await rings.received(delivery)

      #expect(record.all.first == (answered ? "answered" : "end declinedElsewhere"))
      #expect(!record.all.contains { $0.hasPrefix("missed") })
    }
  }

  @Test("a missed call's notice names its call, and a word for it withdraws it")
  func withdrawsTheNotice() async {
    let record = Record()
    let rings = rings(record)
    await rings.started(Self.start())
    await rings.appLocked()
    #expect(record.all.contains("missed call-1"))

    await rings.handledElsewhere(Self.callId, groupId: "g1", .declined)

    #expect(record.all.contains("withdraw call-1"))
  }

  @Test("the session is held until a decline's word has left")
  func holdsTheSessionForTheWord() async {
    let holds = OSAllocatedUnfairLock(initialState: 0)
    let (gate, open) = AsyncStream.makeStream(of: Void.self)
    let rings = GroupRings(
      ports: .fake(
        holdSession: { held in holds.withLock { $0 += held ? 1 : -1 } },
        tell: { _, _, _ in for await _ in gate {} }))
    await rings.started(Self.start())

    await rings.dismiss(Self.callId)
    // The ring's own hold is gone, or goes with the watch that is left
    await rings.forget()
    #expect(holds.withLock { $0 } == 1)

    open.finish()
    #expect(await eventually { holds.withLock { $0 } == 0 })
  }

  @Test("a word that names another group leaves a known call's ring alone")
  func anotherGroupsWord() async {
    let record = Record()
    let rings = rings(record)
    await rings.started(Self.start())

    await rings.handledElsewhere(Self.callId, groupId: "g2", .declined)

    #expect(await rings.currentOffer?.callId == Self.callId)
    #expect(record.all.isEmpty)
    await rings.forget()
  }

  @Test(
    "a word kept before its start holds for the group it named alone", arguments: ["g1", "g2"])
  func wordBeforeTheStart(named: String) async {
    let record = Record()
    let rings = GroupRings(
      ports: .fake(show: { _, _ in }, notify: { record.add("notify \($0)") }))
    await rings.handledElsewhere(Self.callId, groupId: named, .declined)

    await rings.started(Self.start())

    let isOfIt = named == "g1"
    #expect(await rings.currentOffer?.callId == (isOfIt ? nil : Self.callId))
    #expect(record.all.isEmpty)
    await rings.forget()
  }
}
