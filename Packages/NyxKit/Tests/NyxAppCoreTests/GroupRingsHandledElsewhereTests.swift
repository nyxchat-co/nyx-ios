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
        tell: { word, groupId, ageMs in
          record.add("tell \(word.how.rawValue) \(word.callId) \(groupId) \(ageMs)")
        },
        withdraw: { record.add("withdraw \($0)") }))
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

      #expect(
        record.told == (source == .system ? [] : ["tell declined call-1 g1 2000"]),
        "\(String(describing: source))")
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

    #expect(record.told == ["tell declined call-1 g1 1000"])
  }

  @Test("a join is told once however often the call's state comes, a call we started never")
  func joinIsTold() async {
    let record = Record()
    let joined = rings(record)
    await joined.joined(Self.callId)
    await joined.joined(Self.callId)
    #expect(record.told == ["tell joined call-1 g1 2000"])

    let ownRecord = Record()
    await rings(ownRecord, own: true).joined(Self.callId)
    #expect(ownRecord.told.isEmpty)
  }

  @Test(
    "the ring ends as handled elsewhere, with no notice and nothing told back",
    arguments: [CallHandledBody.How.joined, .declined])
  func stopsTheRing(how: CallHandledBody.How) async {
    let record = Record()
    let rings = rings(record)
    await rings.started(Self.start())

    await rings.handledElsewhere(Self.callId, how)

    #expect(await rings.currentOffer == nil)
    #expect(
      record.all == [how == .joined ? "end answeredElsewhere" : "end declinedElsewhere"])
    await rings.forget()
  }

  @Test("the call we are in is left alone by a word that comes for it")
  func engaged() async {
    let record = Record()
    let rings = rings(record)
    await rings.joined(Self.callId)

    await rings.handledElsewhere(Self.callId, .declined)

    #expect(record.all == ["tell joined call-1 g1 2000"])
  }

  @Test("heard before its start, the call neither rings nor notifies")
  func beforeItsStart() async {
    let record = Record()
    let rings = rings(record)

    await rings.handledElsewhere(Self.callId, .declined)
    await rings.started(Self.start())
    // A start that would only have notified, one too old to ring
    await rings.started(
      IncomingGroupCall(
        call: Self.call(), memberCount: 3, silenced: false, receivedAt: 0, notice: .chat))

    #expect(await rings.currentOffer == nil)
    try? await Task.sleep(for: .milliseconds(50))
    #expect(record.all.isEmpty)
  }

  @Test("heard before the gcall-ring is read, its generic ring is not taken over to ring")
  func beforeItsRing() async {
    let record = Record()
    let rings = rings(record, generic: .init(uuid: Self.uuid, answered: false))

    await rings.handledElsewhere(Self.callId, .joined)
    await rings.received(delivery)

    #expect(record.all.isEmpty)
  }

  @Test("heard during the wait for the start, the wait ends, unless the person answered here")
  func duringTheWait() async {
    for answered in [false, true] {
      let record = Record()
      let rings = rings(
        record, generic: .init(uuid: Self.uuid, answered: answered),
        onWait: { await $0.handledElsewhere(Self.callId, .declined) })

      await rings.received(delivery)

      #expect(record.all.first == (answered ? "answered" : "end declinedElsewhere"))
      #expect(!record.all.contains { $0.hasPrefix("notify") })
    }
  }

  @Test("the missed notice goes once every call it was posted for is told of")
  func withdrawsTheNotice() async {
    let record = Record()
    let rings = rings(record)
    await rings.started(Self.start())
    await rings.appLocked()
    await rings.started(Self.start("call-2"))
    await rings.appLocked()

    await rings.handledElsewhere(Self.callId, .declined)
    #expect(!record.all.contains("withdraw missedGroupCall"))
    await rings.handledElsewhere("call-2", .joined)
    #expect(record.all.last == "withdraw missedGroupCall")
  }
}
