import XCTest

/// The lockout ladder after wrong PINs, with the times nyx-android shows: five wrong PINs lock
/// the app for 1 minute, then 5 minutes, 30 minutes, an hour and a day (`PinAttemptManager`),
/// the time left read as `LogInViewModel.formatLockoutTime` words it.
///
/// The first lockout is reached and waited out in real time. The later rungs start from the wrong
/// PINs of the earlier ones, which the launch hook adds to the stored total
/// (`UITestLaunch.pinFailuresArgument`) as if their lockouts had run out, so a test does not wait
/// hours for them.
final class LockoutLadderUITests: XCTestCase {
  override func setUp() {
    continueAfterFailure = false
  }

  /// The fourth wrong PIN warns of the last attempt and the fifth locks the app for a minute. The
  /// lockout outlives a relaunch, which shows its line and raises no modal again, and once it runs
  /// out the PIN pad is back and the PIN opens Home.
  @MainActor
  func testFirstLockoutLastsAMinuteAndRunsOut() throws {
    let nyx = AppUnderTest(for: self)
    try nyx.launchFresh()
    nyx.onboard()
    nyx.relaunch()
    nyx.expect(text: UIText.loginInstruction)

    nyx.enterWrongPinsUntilLockout()

    // 59 seconds as it starts, less the moments the test takes to read it
    let time = nyx.lockoutTime()
    let parts = time.split(separator: " ")
    XCTAssertEqual(parts.last, "seconds", time)
    let seconds = try XCTUnwrap(parts.first.flatMap { Int($0) }, time)
    XCTAssertTrue((45...59).contains(seconds), time)

    nyx.relaunch()
    nyx.expect(text: UIText.lockoutLine, timeout: 10)
    nyx.expectGone(nyx.element(containing: UIText.lockoutLine), timeout: 75)

    nyx.logIn()
  }

  @MainActor
  func testSecondLockoutLastsFiveMinutes() throws {
    try expectLockout(afterEarlierWrongPins: 5, lasting: 5 * 60, reads: "4 minutes")
  }

  @MainActor
  func testThirdLockoutLastsThirtyMinutes() throws {
    try expectLockout(afterEarlierWrongPins: 10, lasting: 30 * 60, reads: "29 minutes")
  }

  @MainActor
  func testFourthLockoutLastsAnHour() throws {
    try expectLockout(afterEarlierWrongPins: 15, lasting: 60 * 60, reads: "59 minutes")
  }

  @MainActor
  func testFifthLockoutLastsADay() throws {
    try expectLockout(afterEarlierWrongPins: 20, lasting: 24 * 60 * 60, reads: "23 hours")
  }

  /// Five more wrong PINs after `earlier` ones lock the app for `lasting` seconds, which reads
  /// `time` as the lockout starts.
  ///
  /// The time left counts down while the test looks for the modal and reads it, which on a loaded
  /// machine takes seconds, and a rung reads a minute, an hour or a day less once that much has
  /// gone. So the reading is held to what the rung can read at the moment it was taken: it is
  /// `time`, or what `time` turns into after the seconds the test spent (`LockoutReading`).
  @MainActor
  private func expectLockout(
    afterEarlierWrongPins earlier: Int, lasting: Int, reads time: String,
    file: StaticString = #filePath, line: UInt = #line
  ) throws {
    let nyx = AppUnderTest(for: self)
    try nyx.launchFresh()
    nyx.onboard(file: file, line: line)
    nyx.relaunch(pinFailures: earlier)
    nyx.expect(text: UIText.loginInstruction, file: file, line: line)

    let began = nyx.enterWrongPinsUntilLockout(file: file, line: line)
    let reading = nyx.lockoutTime(file: file, line: line)
    let spent = Date().timeIntervalSince(began)

    XCTAssertTrue(
      LockoutReading.isPossible(reading, lasting: lasting, after: spent),
      "\(reading) is not what \(lasting) seconds read after \(spent)", file: file, line: line)
    // As the lockout starts, with the test quick, it is the time the rung is known by
    if spent < 20 {
      XCTAssertEqual(reading, time, file: file, line: line)
    }
  }
}

/// What the lockout modal's time can read: "59 seconds", "4 minutes", "23 hours", its unit rounded
/// down.
enum LockoutReading {
  /// Whether `reading` can be the time left of a lockout of `lasting` seconds, read `spent`
  /// seconds after the last wrong PIN began to be typed. The time left is then between
  /// `lasting - spent` and `lasting`, and `reading` stands for the span of its unit that starts at
  /// its number.
  static func isPossible(_ reading: String, lasting: Int, after spent: TimeInterval) -> Bool {
    let parts = reading.split(separator: " ")
    guard parts.count == 2, let number = Int(parts[0]) else { return false }
    let unit: Int
    switch parts[1] {
    case "second", "seconds": unit = 1
    case "minute", "minutes": unit = 60
    case "hour", "hours": unit = 3_600
    case "day", "days": unit = 86_400
    default: return false
    }
    let from = number * unit
    let to = from + unit - 1
    return Double(from) <= Double(lasting) && Double(to) >= Double(lasting) - spent
  }
}
