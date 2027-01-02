import XCTest

/// The app as the UI tests drive it: launched through NyxAppCore's launch hook (`UITestLaunch`),
/// found by the texts a user reads and by the accessibility identifiers of nyx-android's
/// `NyxTestTags`, never over the network (every launch passes `LaunchHook.uiTestArgument`, so the
/// app runs with no mediator whatever the build names, and the seeded directory is read from its
/// cache).
///
/// Every test starts with `launchFresh()`, which opens the app as a new install opens it, so no
/// test depends on another's state; `relaunch()` starts the app again over what the test left.
///
/// The system's notification permission alert is answered with Allow by an interruption monitor,
/// whenever it stands in the way of a tap, a swipe or typing. The app asks once per install, as
/// the terms' Finish opens Home or at a login (`RequestNotificationPermissionUseCase`), and only
/// while the simulator has not decided for the app, which a fresh start cannot reset: whether the
/// alert shows, and over which screen, depends on the simulator's history, so no test waits for it.
@MainActor
final class AppUnderTest {
  /// The PIN every test sets up.
  static let pin = "123456"
  /// A PIN that is not `pin`.
  static let wrongPin = "654321"
  /// The display name every test picks.
  static let displayName = "Mark"

  /// How long a screen may take to appear: the first screen after the terms opens the session,
  /// whose key derivation and database open take a few seconds on the simulator.
  static let timeout: TimeInterval = 30

  let app = XCUIApplication()

  /// The app as `test` drives it, the notification permission alert answered for the test's
  /// length.
  init(for test: XCTestCase) {
    test.addUIInterruptionMonitor(withDescription: "Notification permission") { alert in
      Self.allowNotifications(alert)
    }
  }

  /// Launches the app as a new install opens it (`UITestLaunch.freshStartArgument`), in English;
  /// with `directory`, the organisation directory is seeded from the signed fixture; with
  /// `seedChat`, a conversation with a message of the peer's is stored once the PIN has opened the
  /// session (`UITestLaunch.seedChatArgument`).
  func launchFresh(directory: Bool = false, seedChat: Bool = false) throws {
    app.launchArguments = Self.launchArguments + [LaunchHook.freshStartArgument]
    if seedChat { app.launchArguments += [LaunchHook.seedChatArgument] }
    app.launchEnvironment = [:]
    if directory {
      app.launchEnvironment[LaunchHook.directoryEnvironmentKey] =
        try DirectoryFixture.signedDocument().base64EncodedString()
    }
    app.launch()
  }

  /// Takes the app out of the foreground and waits until it is not in it, then ends it. A setting
  /// moves its switch at once and persists in a task that follows, which a kill straight after
  /// the switch moved can beat; an app that has been sent away has run the work it had queued.
  func relaunchAfterSettling(pinFailures: Int? = nil, stagedShare: Bool = false) {
    XCUIDevice.shared.press(.home)
    let away = XCTNSPredicateExpectation(
      predicate: NSPredicate(
        format: "state != %d", XCUIApplication.State.runningForeground.rawValue),
      object: app)
    XCTAssertEqual(
      XCTWaiter().wait(for: [away], timeout: Self.timeout), .completed,
      "The app stays in the foreground")
    relaunch(pinFailures: pinFailures, stagedShare: stagedShare)
  }

  /// Starts the app again over what the test left; with `pinFailures`, the stored total of wrong
  /// PINs is raised to it first (`UITestLaunch.pinFailuresArgument`).
  ///
  /// With `stagedShare`, the app finds a share the extension staged (a picture and a line of text)
  /// and, once signed in, one conversation to place it in (`UITestLaunch.stagedShareArgument`).
  func relaunch(pinFailures: Int? = nil, stagedShare: Bool = false) {
    app.terminate()
    app.launchArguments = Self.launchArguments
    if let pinFailures {
      app.launchArguments += [LaunchHook.pinFailuresArgument, String(pinFailures)]
    }
    if stagedShare {
      app.launchArguments += [LaunchHook.stagedShareArgument]
    }
    app.launch()
  }

  /// The arguments of every launch: the system language the app starts in when no language is
  /// picked in it, each a key and its value, then the hook's UI test argument.
  private static let launchArguments = [
    "-AppleLanguages", "(en)", "-AppleLocale", "en_US", LaunchHook.uiTestArgument,
  ]

  // MARK: - Finding things

  /// The first element whose label contains `text`: a `Text` with a line break in it is one
  /// element whose label has the break.
  func element(containing text: String) -> XCUIElement {
    app.descendants(matching: .any)
      .matching(NSPredicate(format: "label CONTAINS %@", text)).firstMatch
  }

  /// The button whose label is `label`, or starts with it: a settings row reads its label and
  /// then its supporting text.
  func button(_ label: String) -> XCUIElement {
    controls.matching(
      NSPredicate(format: "label == %@ OR label BEGINSWITH %@", label, label + ",")
    ).firstMatch
  }

  /// The first button whose label contains `text`: a row that reads its parts as one.
  func button(containing text: String) -> XCUIElement {
    controls.matching(NSPredicate(format: "label CONTAINS %@", text)).firstMatch
  }

  /// The buttons, the ones with the toggle trait among them (a settings switch row, the terms'
  /// checkbox), which XCUITest types as toggles or switches.
  private var controls: XCUIElementQuery {
    let types: [XCUIElement.ElementType] = [.button, .toggle, .switch]
    return app.descendants(matching: .any).matching(
      NSPredicate(format: "elementType IN %@", types.map { NSNumber(value: $0.rawValue) }))
  }

  /// The text field or text view whose placeholder is `placeholder`.
  func field(placeholder: String) -> XCUIElement {
    app.descendants(matching: .any)
      .matching(NSPredicate(format: "placeholderValue == %@", placeholder)).firstMatch
  }

  /// How many elements have a label that contains `text`.
  func count(containing text: String) -> Int {
    app.descendants(matching: .any)
      .matching(NSPredicate(format: "label CONTAINS %@", text)).count
  }

  /// Drags across the row that `element` is in, at its height, from near the start edge to near
  /// the end: far past the swipe to reply's threshold, with a hold too short to be a long press.
  /// The element itself may be a short line of text, so the drag spans the window, not the
  /// element.
  func dragAcrossRow(of element: XCUIElement, file: StaticString = #filePath, line: UInt = #line) {
    expect(element, file: file, line: line)
    let window = app.windows.firstMatch.frame
    let y = element.frame.midY
    func point(_ fraction: CGFloat) -> XCUICoordinate {
      app.coordinate(withNormalizedOffset: .zero)
        .withOffset(CGVector(dx: window.minX + window.width * fraction, dy: y))
    }
    point(0.2).press(forDuration: 0.05, thenDragTo: point(0.8))
  }

  /// The text whose label is exactly `label`.
  func staticText(_ label: String) -> XCUIElement {
    app.staticTexts.matching(NSPredicate(format: "label == %@", label)).firstMatch
  }

  /// The element whose accessibility identifier is `identifier`.
  func element(identifier: String) -> XCUIElement {
    app.descendants(matching: .any).matching(identifier: identifier).firstMatch
  }

  /// Waits for `element` to be on screen, failing the test when it does not come.
  @discardableResult
  func expect(
    _ element: XCUIElement, timeout: TimeInterval = AppUnderTest.timeout,
    file: StaticString = #filePath, line: UInt = #line
  ) -> XCUIElement {
    XCTAssertTrue(
      element.waitForExistence(timeout: timeout), "Not on screen: \(element)", file: file,
      line: line)
    return element
  }

  /// Waits for an element whose label contains `text`.
  @discardableResult
  func expect(
    text: String, timeout: TimeInterval = AppUnderTest.timeout,
    file: StaticString = #filePath, line: UInt = #line
  ) -> XCUIElement {
    expect(element(containing: text), timeout: timeout, file: file, line: line)
  }

  /// Waits for `element` to say `value`: a switch's "On" or "Off".
  func expect(
    _ element: XCUIElement, value: String, timeout: TimeInterval = AppUnderTest.timeout,
    file: StaticString = #filePath, line: UInt = #line
  ) {
    expect(element, timeout: timeout, file: file, line: line)
    let says = XCTNSPredicateExpectation(
      predicate: NSPredicate(format: "value == %@", value), object: element)
    XCTAssertEqual(
      XCTWaiter().wait(for: [says], timeout: timeout), .completed,
      "\(element) says \(String(describing: element.value)), not \(value)", file: file, line: line)
  }

  /// Waits for `element`'s label to contain `text`: a settings row that shows its value.
  func expect(
    _ element: XCUIElement, labelContaining text: String,
    timeout: TimeInterval = AppUnderTest.timeout, file: StaticString = #filePath,
    line: UInt = #line
  ) {
    expect(element, timeout: timeout, file: file, line: line)
    let says = XCTNSPredicateExpectation(
      predicate: NSPredicate(format: "label CONTAINS %@", text), object: element)
    XCTAssertEqual(
      XCTWaiter().wait(for: [says], timeout: timeout), .completed,
      "\(element) does not say \(text)", file: file, line: line)
  }

  /// Waits for `element` to leave the screen, failing the test when it stays.
  func expectGone(
    _ element: XCUIElement, timeout: TimeInterval = AppUnderTest.timeout,
    file: StaticString = #filePath, line: UInt = #line
  ) {
    let gone = XCTNSPredicateExpectation(
      predicate: NSPredicate(format: "exists == false"), object: element)
    XCTAssertEqual(
      XCTWaiter().wait(for: [gone], timeout: timeout), .completed, "Still on screen: \(element)",
      file: file, line: line)
  }

  /// Waits for `element` to stop moving: its frame the same in two reads in a row. A screen that
  /// slides in, a list that is still coasting after a swipe and a row that a late section pushes
  /// down all have a frame that is no place to tap until they settle; the app's idle wait does
  /// not always cover them when the machine is loaded.
  func expectSteady(
    _ element: XCUIElement, timeout: TimeInterval = AppUnderTest.timeout,
    file: StaticString = #filePath, line: UInt = #line
  ) {
    let deadline = Date().addingTimeInterval(timeout)
    var previous = element.frame
    while Date() < deadline {
      let current = element.frame
      if current == previous { return }
      previous = current
    }
    XCTFail("Still moving: \(element)", file: file, line: line)
  }

  /// Waits for `element` to be enabled and to stop moving, then taps it.
  func tap(
    _ element: XCUIElement, timeout: TimeInterval = AppUnderTest.timeout,
    file: StaticString = #filePath, line: UInt = #line
  ) {
    expect(element, timeout: timeout, file: file, line: line)
    let enabled = XCTNSPredicateExpectation(
      predicate: NSPredicate(format: "isEnabled == true"), object: element)
    XCTAssertEqual(
      XCTWaiter().wait(for: [enabled], timeout: timeout), .completed, "Not enabled: \(element)",
      file: file, line: line)
    expectSteady(element, timeout: timeout, file: file, line: line)
    element.tap()
  }

  // MARK: - The PIN

  /// Types `pin` on the PIN keypad, key by key, by the keys' test tags.
  func enterPin(_ pin: String, file: StaticString = #filePath, line: UInt = #line) {
    for digit in pin {
      let key = element(identifier: TestTag.pinKey(digit))
      expect(key, file: file, line: line)
      key.tap()
    }
  }

  /// Types wrong PINs on the login screen until the app locks, five of them as nyx-android's
  /// `PinAttemptManager` counts: three that say how many attempts are left, a fourth that warns
  /// of the last one, closed with "I understand", and a fifth that locks the app.
  ///
  /// - Returns: when the fifth wrong PIN began to be typed, which the lockout starts after.
  @discardableResult
  func enterWrongPinsUntilLockout(file: StaticString = #filePath, line: UInt = #line) -> Date {
    for remaining in [4, 3, 2] {
      enterPin(Self.wrongPin, file: file, line: line)
      expect(text: UIText.incorrectPin(remaining: remaining), file: file, line: line)
    }

    enterPin(Self.wrongPin, file: file, line: line)
    expect(text: UIText.securityWarningTitle, file: file, line: line)
    expect(text: UIText.lastAttemptWarning, file: file, line: line)
    tap(button(UIText.iUnderstand), file: file, line: line)
    expectGone(element(containing: UIText.securityWarningTitle), file: file, line: line)

    let lastPinBegan = Date()
    enterPin(Self.wrongPin, file: file, line: line)
    expect(text: UIText.accountLocked, file: file, line: line)
    return lastPinBegan
  }

  /// The time left that the lockout modal states ("4 minutes"), as the app words it.
  func lockoutTime(file: StaticString = #filePath, line: UInt = #line) -> String {
    let message = expect(text: UIText.accountLockedMessage, file: file, line: line).label
    guard let start = message.range(of: UIText.accountLockedTimePrefix),
      let end = message.range(of: ".", range: start.upperBound..<message.endIndex)
    else {
      XCTFail("No time in the lockout message: \(message)", file: file, line: line)
      return ""
    }
    return String(message[start.upperBound..<end.lowerBound])
  }

  // MARK: - Onboarding and login

  /// Picks Standard on the privacy level step, whose Continue is off until a level is picked, and
  /// waits for the step to leave: the next one has a Continue of its own.
  func chooseStandardLevel(file: StaticString = #filePath, line: UInt = #line) {
    expect(text: UIText.privacySetupTitle, file: file, line: line)
    tap(button(UIText.privacyLevelStandard), file: file, line: line)
    tap(button(UIText.privacySetupContinue), file: file, line: line)
    expectGone(element(containing: UIText.privacySetupTitle), file: file, line: line)
  }

  /// Leaves the subscription step free of charge, where the store has plans to show.
  func continueFreeIfOffered() {
    let free = button(UIText.paywallContinueFree)
    if free.waitForExistence(timeout: 12) { free.tap() }
  }

  /// Walks a new install from Welcome to Home: PIN setup, the Standard privacy level, the
  /// appearance kept, the biometrics skipped, the display name and the subscription step.
  func onboard(file: StaticString = #filePath, line: UInt = #line) {
    tap(button(UIText.welcomeSetUp), file: file, line: line)

    expect(text: UIText.pinSetupTitle, file: file, line: line)
    enterPin(Self.pin, file: file, line: line)
    expect(text: UIText.pinSetupConfirm, file: file, line: line)
    enterPin(Self.pin, file: file, line: line)

    chooseStandardLevel(file: file, line: line)
    tap(button(UIText.appearanceContinue), file: file, line: line)
    tap(button(UIText.biometricsMaybeLater), file: file, line: line)

    expect(text: UIText.aboutYouTitle, file: file, line: line)
    let name = app.textFields.firstMatch
    tap(name, file: file, line: line)
    name.typeText(Self.displayName)
    tap(button(UIText.aboutYouNext), file: file, line: line)

    continueFreeIfOffered()

    expectHome(file: file, line: line)
  }

  /// Waits for Home on the Chats tab: the round button that starts a new conversation, which only
  /// the Chats screen draws (its title's text is the Chats tab button's label too), and the tab
  /// bar.
  func expectHome(file: StaticString = #filePath, line: UInt = #line) {
    expect(element(identifier: TestTag.newConversationFab), file: file, line: line)
    expect(button(UIText.tabChats), file: file, line: line)
  }

  /// Waits for the login screen, then enters the PIN and waits for Home.
  func logIn(file: StaticString = #filePath, line: UInt = #line) {
    expect(text: UIText.loginInstruction, file: file, line: line)
    enterPin(Self.pin, file: file, line: line)
    expectHome(file: file, line: line)
  }

  /// Taps Allow on `alert`, the system's notification permission alert, the one system alert the
  /// flows raise: its button labelled Allow, or, on a simulator in another language, the second of
  /// its two buttons. False, with nothing tapped, for an alert that has neither.
  private static func allowNotifications(_ alert: XCUIElement) -> Bool {
    let allow = alert.buttons.matching(NSPredicate(format: "label == %@", "Allow")).firstMatch
    if allow.exists {
      allow.tap()
      return true
    }
    guard alert.buttons.count == 2 else { return false }
    alert.buttons.element(boundBy: 1).tap()
    return true
  }

  // MARK: - Home

  /// Opens the tab whose title is `title`.
  func openTab(_ title: String, file: StaticString = #filePath, line: UInt = #line) {
    tap(button(title), file: file, line: line)
  }

  /// Scrolls the tab up until `element` ends above the tab bar, which the tab's content scrolls
  /// under: XCUITest taps an element in its middle, which may be the bar's.
  func scrollAboveTabBar(
    _ element: XCUIElement, file: StaticString = #filePath, line: UInt = #line
  ) {
    let tabBarTop = expect(button(UIText.tabChats), file: file, line: line).frame.minY
    expect(element, file: file, line: line)
    for _ in 0..<5 where element.frame.maxY > tabBarTop {
      app.swipeUp(velocity: .slow)
    }
    // The list may still be coasting from the last swipe
    expectSteady(element, file: file, line: line)
    XCTAssertLessThanOrEqual(
      element.frame.maxY, tabBarTop, "Under the tab bar: \(element)", file: file, line: line)
  }

  // MARK: - Time

  /// Sends the app to the background for `seconds`, then brings it back.
  func background(for seconds: TimeInterval) {
    XCUIDevice.shared.press(.home)
    pause(seconds)
    app.activate()
  }

  /// Lets `seconds` pass.
  func pause(_ seconds: TimeInterval) {
    let never = XCTestExpectation(description: "\(seconds) seconds pass")
    _ = XCTWaiter().wait(for: [never], timeout: seconds)
  }
}

/// The launch hook's arguments and environment keys (`UITestLaunch` in NyxAppCore), which the
/// UI tests cannot import: NyxAppCoreTests' `UITestCopiesTests` reads this file and holds each
/// value to the hook's.
enum LaunchHook {
  static let uiTestArgument = "-NyxUITest"
  static let freshStartArgument = "-NyxUITestFreshStart"
  static let pinFailuresArgument = "-NyxUITestPinFailures"
  static let seedChatArgument = "-NyxUITestSeedChat"
  static let stagedShareArgument = "-NyxUITestStagedShare"
  static let directoryEnvironmentKey = "NYX_UITEST_DIRECTORY"
}

/// The accessibility identifiers of nyx-android's `NyxTestTags`, which the app sets from
/// NyxDesignSystem's `NyxTestTags` and the UI tests cannot import: NyxAppCoreTests'
/// `UITestCopiesTests` reads this file and holds each value to the one of `NyxTestTags` under the
/// same name.
enum TestTag {
  static let newConversationFab = "fab_new_conversation"
  static let newWhistleFab = "fab_new_whistle"
  static let sendMessageFab = "fab_send_message"
  static let orgDirectorySearch = "org_directory_search"
  static let orgDirectoryList = "org_directory_list"
  static let orgDetailStartWhistle = "org_detail_start_whistle"
  static let transferPasteCode = "transfer_paste_code"
  static let transferUseCode = "transfer_use_code"

  /// A digit key of the PIN keypad, `pin_key_7` for 7.
  static func pinKey(_ digit: Character) -> String { "pin_key_\(digit)" }
}

/// The signed organisation directory fixture shared with nyx-android, a resource of this bundle
/// (`NyxUITests/Fixtures/directory_fixture.json`): a copy that `UITestCopiesTests` holds byte for
/// byte to `Packages/NyxCore/Tests/Fixtures/directory_fixture.json`.
enum DirectoryFixture {
  /// The fixture in the UI test bundle.
  static func url() throws -> URL {
    try XCTUnwrap(
      Bundle(for: AppUnderTest.self).url(forResource: "directory_fixture", withExtension: "json"),
      "directory_fixture.json is not in the UI test bundle")
  }

  /// The fixture's signed document, `directory_signed` with its `sig`, as the mediator serves it.
  static func signedDocument() throws -> Data {
    let fixture = try XCTUnwrap(
      JSONSerialization.jsonObject(with: Data(contentsOf: url())) as? [String: Any])
    let signed = try XCTUnwrap(fixture["directory_signed"])
    return try JSONSerialization.data(withJSONObject: signed)
  }
}
