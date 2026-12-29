import Testing

@testable import NyxGroupCall

@Suite struct GroupCallKeyPlanTests {
  typealias Plan = GroupCallKeyPlan

  /// A plan with `pids` in the room since the start, each its own member, all proven.
  private func proven(_ pids: [String]) -> Plan {
    var plan = Plan()
    for pid in pids {
      _ = plan.handle(.peerPresent(pid, member: "m-\(pid)", now: 0))
      _ = plan.handle(.proved(pid, member: "m-\(pid)", now: 0))
      _ = plan.handle(.keyReceived(from: pid))
    }
    return plan
  }

  @Test(
    "a pid that was here before us is asked for its key, and sent ours once for the packet that proves it",
    arguments: [true, false])
  func thoseAlreadyThere(provesByNeed: Bool) {
    var plan = Plan()
    #expect(plan.handle(.peerPresent("a", member: "m", now: 0)) == [.sendNeed(to: "a")])
    #expect(
      plan.handle(.proved("a", member: "m", now: 100)) == [.sendOwn(to: ["a"], index: 0)])
    #expect(
      plan.handle(provesByNeed ? .needReceived(from: "a", now: 100) : .keyReceived(from: "a"))
        .isEmpty)
    #expect(plan.handle(.proved("a", member: "m", now: 5_099)).isEmpty)
    #expect(plan.handle(.needReceived(from: "a", now: 5_099)).isEmpty)
    #expect(plan.handle(.needReceived(from: "a", now: 5_100)) == [.sendOwn(to: ["a"], index: 0)])
  }

  @Test func joinsAreWelcomedOnlyOnceProvenAndProofsInOneWindowShareOneRatchetStep() {
    var plan = Plan()
    _ = plan.handle(.peerJoined("a", member: "ma", now: 1_000))
    _ = plan.handle(.peerJoined("b", member: "mb", now: 1_100))
    #expect(plan.handle(.tick(now: 1_400)).filter(Self.isRatchet).isEmpty)

    _ = plan.handle(.proved("a", member: "ma", now: 2_000))
    _ = plan.handle(.proved("b", member: "mb", now: 2_300))
    #expect(plan.handle(.tick(now: 2_499)).filter(Self.isRatchet).isEmpty)
    #expect(plan.handle(.tick(now: 2_500)) == [.ratchetAndSend(to: ["a", "b"], index: 0)])
    #expect(plan.handle(.tick(now: 9_000)).filter(Self.isRatchet).isEmpty)
  }

  @Test func anUnprovenJoinerCausesNoRatchetStep() {
    var plan = Plan()
    _ = plan.handle(.peerJoined("n", member: "mn", now: 0))
    for now in stride(from: Int64(500), through: 20_000, by: 500) {
      #expect(plan.handle(.tick(now: now)).filter(Self.isRatchet).isEmpty)
    }
    _ = plan.handle(.peerLeft("n", now: 21_000))
    #expect(plan.handle(.tick(now: 30_000)).filter(Self.isRotation).isEmpty)
  }

  @Test func aNeedFromAJoinerProvesItAndIsAnsweredByTheWelcomeNotByTheCurrentKey() {
    var plan = Plan()
    _ = plan.handle(.peerJoined("n", member: "mn", now: 0))
    _ = plan.handle(.proved("n", member: "mn", now: 100))
    #expect(plan.handle(.needReceived(from: "n", now: 100)).isEmpty)
    #expect(plan.provenPids == ["n"])
    #expect(plan.handle(.tick(now: 600)) == [.ratchetAndSend(to: ["n"], index: 0)])
  }

  @Test func leavesWithinThreeSecondsShareOneRotationInPlaceThatActivatesQuarterSecondLater() {
    var plan = proven(["a", "b", "c"])
    #expect(plan.handle(.peerLeft("a", now: 10_000)) == [.dropKeys(of: "a")])
    _ = plan.handle(.peerLeft("b", now: 12_000))
    #expect(plan.handle(.tick(now: 14_999)).filter(Self.isRotation).isEmpty)
    #expect(plan.handle(.tick(now: 15_000)) == [.rotate(to: ["c"], index: 0)])
    #expect(plan.handle(.tick(now: 15_249)).isEmpty)
    #expect(plan.handle(.tick(now: 15_250)) == [.activate(index: 0)])
    #expect(plan.activeIndex == 0)
  }

  @Test func aStreamOfLeavesIsRotatedAtTenSecondsAtMost() {
    var plan = proven(["a", "b", "c", "d", "e", "f"])
    _ = plan.handle(.peerLeft("a", now: 0))
    _ = plan.handle(.peerLeft("b", now: 2_900))
    _ = plan.handle(.peerLeft("c", now: 5_800))
    _ = plan.handle(.peerLeft("d", now: 8_700))
    #expect(plan.nextDue == 10_000)
    #expect(plan.handle(.tick(now: 10_000)) == [.rotate(to: ["e", "f"], index: 0)])
  }

  @Test func rotationGoesToProvenPidsOnly() {
    var plan = proven(["a", "b"])
    _ = plan.handle(.peerJoined("u", member: "mu", now: 100))
    _ = plan.handle(.peerLeft("a", now: 200))
    #expect(plan.handle(.tick(now: 3_200)) == [.rotate(to: ["b"], index: 0)])
  }

  @Test func aLeaverThatHeldNoKeyOfOursNeedsNoRotation() {
    var plan = Plan()
    _ = plan.handle(.peerPresent("g", member: "ghost", now: 0))
    _ = plan.handle(.peerPresent("a", member: "ma", now: 0))
    _ = plan.handle(.proved("a", member: "ma", now: 0))
    _ = plan.handle(.peerLeft("g", now: 100))
    #expect(plan.handle(.tick(now: 4_000)).filter(Self.isRotation).isEmpty)
    _ = plan.handle(.peerLeft("a", now: 5_000))
    #expect(plan.handle(.tick(now: 8_000)).contains { Self.isRotation($0) })
  }

  @Test func aJoinerProvenDuringARotationGetsThatRotationsKeyNotARatchetStep() {
    var plan = proven(["a", "b"])
    _ = plan.handle(.peerLeft("a", now: 100))
    _ = plan.handle(.peerJoined("n", member: "mn", now: 200))
    _ = plan.handle(.proved("n", member: "mn", now: 300))
    #expect(plan.handle(.tick(now: 3_100)) == [.rotate(to: ["b", "n"], index: 0)])
  }

  @Test func aRatchetStepWaitsForTheRotationItWouldOutlive() {
    var plan = proven(["a", "b"])
    _ = plan.handle(.peerLeft("a", now: 100))
    _ = plan.handle(.tick(now: 3_100))
    _ = plan.handle(.peerJoined("n", member: "mn", now: 3_150))
    _ = plan.handle(.proved("n", member: "mn", now: 3_160))
    #expect(plan.handle(.tick(now: 3_350)) == [.activate(index: 0)])
    #expect(plan.handle(.tick(now: 3_660)) == [.ratchetAndSend(to: ["n"], index: 0)])
  }

  @Test func aMissingKeyIsAskedForAfterThreeSecondsAndEveryFiveAfter() {
    var plan = proven(["a"])
    _ = plan.handle(.peerPresent("b", member: "mb", now: 0))
    _ = plan.handle(.proved("b", member: "mb", now: 0))
    #expect(plan.handle(.tick(now: 2_999)).isEmpty)
    #expect(plan.handle(.tick(now: 3_000)) == [.sendNeed(to: "b")])
    #expect(plan.handle(.tick(now: 7_999)).isEmpty)
    #expect(plan.handle(.tick(now: 8_000)) == [.sendNeed(to: "b")])
    _ = plan.handle(.keyReceived(from: "b"))
    #expect(plan.handle(.tick(now: 13_000)).isEmpty)
  }

  @Test func anUnprovenPidIsAskedForItsKeyThreeTimesAndThenLeftAlone() {
    var plan = Plan()
    #expect(plan.handle(.peerPresent("a", member: "ma", now: 0)) == [.sendNeed(to: "a")])
    #expect(plan.handle(.tick(now: 3_000)) == [.sendNeed(to: "a")])
    #expect(plan.handle(.tick(now: 8_000)) == [.sendNeed(to: "a")])
    #expect(plan.handle(.tick(now: 13_000)).isEmpty)
    #expect(plan.nextDue == 18_000)
  }

  @Test func anUnprovenPidIsAskedThreeTimesAgainAfterAReconnection() {
    var plan = Plan()
    let needs = { (from: Int64, to: Int64) in
      stride(from: from, through: to, by: 1_000).filter {
        plan.handle(.tick(now: $0)).contains(.sendNeed(to: "a"))
      }
    }
    _ = plan.handle(.peerPresent("a", member: "ma", now: 0))
    #expect(needs(1_000, 30_000) == [3_000, 8_000])
    _ = plan.handle(.reconnected(now: 30_000))
    #expect(needs(31_000, 60_000) == [35_000, 40_000])
  }

  @Test func aNewcomerIsAskedForItsKeyAtOnceAndAgainFiveSecondsLater() {
    var plan = Plan()
    #expect(plan.handle(.peerJoined("n", member: "mn", now: 1_000)) == [.sendNeed(to: "n")])
    #expect(plan.handle(.tick(now: 5_999)).filter { $0 == .sendNeed(to: "n") }.isEmpty)
    #expect(plan.handle(.tick(now: 6_000)).contains(.sendNeed(to: "n")))
  }

  @Test func aNeedFromSomeoneNotInTheRoomIsIgnored() {
    var plan = Plan()
    #expect(plan.handle(.needReceived(from: "x", now: 0)).isEmpty)
  }

  @Test func aNeedProvesItsSender() {
    var plan = Plan()
    _ = plan.handle(.peerPresent("a", member: "ma", now: 0))
    #expect(plan.provenPids.isEmpty)
    _ = plan.handle(.proved("a", member: "ma", now: 10))
    _ = plan.handle(.needReceived(from: "a", now: 10))
    #expect(plan.provenPids == ["a"])
  }

  @Test func aMemberHasEightBlindNeedsOutAndAProofGivesBackWhatItsPidCost() {
    var plan = Plan()
    for n in 1...7 {
      #expect(plan.handle(.peerPresent("p\(n)", member: "m", now: 0)) == [.sendNeed(to: "p\(n)")])
    }
    #expect(plan.handle(.peerJoined("p8", member: "m", now: 0)) == [.sendNeed(to: "p8")])
    #expect(plan.handle(.peerPresent("p9", member: "m", now: 0)) == [.cover(to: ["p9"])])
    #expect(plan.handle(.peerPresent("other", member: "o", now: 0)) == [.sendNeed(to: "other")])

    _ = plan.handle(.proved("p1", member: "m", now: 1))
    #expect(plan.handle(.peerPresent("p10", member: "m", now: 2)) == [.sendNeed(to: "p10")])
    #expect(plan.handle(.peerPresent("p11", member: "m", now: 2)) == [.cover(to: ["p11"])])
    // A proven pid costs nothing
    #expect(plan.handle(.keyFailed("p1", now: 100)) == [.sendNeed(to: "p1")])
  }

  @Test func aFailingKeyIsAskedForAtMostOncePerFiveSecondsPerPid() {
    var plan = proven(["a", "b"])
    #expect(plan.handle(.keyFailed("a", now: 1_000)) == [.sendNeed(to: "a")])
    #expect(plan.handle(.keyFailed("a", now: 5_999)).isEmpty)
    #expect(plan.handle(.keyFailed("b", now: 2_000)) == [.sendNeed(to: "b")])
    #expect(plan.handle(.keyFailed("a", now: 6_000)) == [.sendNeed(to: "a")])
    #expect(plan.handle(.keyFailed("nobody", now: 7_000)).isEmpty)
  }

  @Test func aFailingKeyOfAProvenPidIsAskedForAgainUntilAKeyArrives() {
    var plan = proven(["a"])
    #expect(plan.handle(.keyFailed("a", now: 1_000)) == [.sendNeed(to: "a")])
    #expect(plan.handle(.tick(now: 5_999)).isEmpty)
    #expect(plan.handle(.tick(now: 6_000)) == [.sendNeed(to: "a")])
    _ = plan.handle(.keyReceived(from: "a"))
    #expect(plan.handle(.tick(now: 20_000)).isEmpty)
  }

  @Test func aKeyThatFailsSoonAfterTheLastNeedIsAskedForOnceThatIsFiveSecondsOld() {
    var plan = proven(["a"])
    #expect(plan.handle(.keyFailed("a", now: 1_000)) == [.sendNeed(to: "a")])
    _ = plan.handle(.keyReceived(from: "a"))
    #expect(plan.handle(.keyFailed("a", now: 4_000)).isEmpty)
    #expect(plan.nextDue == 6_000)
    #expect(plan.handle(.tick(now: 6_000)) == [.sendNeed(to: "a")])
  }

  @Test func aFailingKeyOfAnUnprovenPidSendsNothingAndSpendsNoBlindSend() {
    var plan = Plan()
    _ = plan.handle(.peerPresent("p1", member: "m", now: 0))
    #expect(plan.handle(.keyFailed("p1", now: 100)).isEmpty)
    #expect(plan.handle(.keyFailed("p1", now: 9_000)).isEmpty)
    #expect(plan.handle(.peerJoined("p2", member: "m", now: 9_000)) == [.sendNeed(to: "p2")])
  }

  @Test(
    "a reconnect sends our key to the proven pids and a need to every pid",
    arguments: [
      (
        ["a", "b"], ["u"],
        [Plan.Effect.resend(to: ["a", "b"], index: 0), .needRound(to: ["a", "b", "u"])]
      ),
      ([], ["u"], [Plan.Effect.resend(to: [], index: 0), .needRound(to: ["u"])]),
      ([], [], []),
    ])
  func reconnect(proven provenPids: [String], unproven: [String], effects: [Plan.Effect]) {
    var plan = proven(provenPids)
    for pid in unproven { _ = plan.handle(.peerPresent(pid, member: "m-\(pid)", now: 10)) }
    #expect(plan.handle(.reconnected(now: 20)) == effects)
  }

  @Test func aProofBeforeTheRoomReportsThePidWaitsForThatReport() {
    var plan = Plan()
    #expect(plan.handle(.proved("x", member: "mx", now: 0)).isEmpty)
    _ = plan.handle(.keyReceived(from: "x"))
    #expect(plan.provenPids.isEmpty)
    #expect(plan.presentPids.isEmpty)
    #expect(
      plan.handle(.peerPresent("x", member: "mx", now: 10)) == [.sendOwn(to: ["x"], index: 0)])
    #expect(plan.provenPids == ["x"])
    #expect(plan.handle(.tick(now: 10_000)).isEmpty)
  }

  @Test(
    "a joiner whose proof came first is sent a need, which proves us to it, and then the welcome",
    arguments: [true, false])
  func proofBeforeAJoin(broughtKey: Bool) {
    var plan = Plan()
    _ = plan.handle(.proved("x", member: "mx", now: 0))
    if broughtKey { _ = plan.handle(.keyReceived(from: "x")) }
    #expect(plan.handle(.peerJoined("x", member: "mx", now: 10)) == [.sendNeed(to: "x")])
    #expect(plan.handle(.tick(now: 510)) == [.ratchetAndSend(to: ["x"], index: 0)])
  }

  @Test func aParkedProofDiesWithALeave() {
    var plan = Plan()
    _ = plan.handle(.proved("x", member: "mx", now: 0))
    _ = plan.handle(.peerLeft("x", now: 5))
    _ = plan.handle(.peerJoined("x", member: "mx", now: 10))
    #expect(plan.provenPids.isEmpty)
  }

  private static func isRatchet(_ effect: Plan.Effect) -> Bool {
    if case .ratchetAndSend = effect { true } else { false }
  }

  private static func isRotation(_ effect: Plan.Effect) -> Bool {
    if case .rotate = effect { true } else { false }
  }
}
