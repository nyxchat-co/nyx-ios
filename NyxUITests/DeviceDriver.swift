import CryptoKit
import Network
import UIKit
import XCTest

/// A remote control for a phone that already has Nyx installed, driven from the Mac by
/// `scripts/e2e/iosdrive.py`. It is not a test of anything: `testDrive` attaches to the installed
/// app, listens on a TCP port, runs each command the Mac sends and answers it, until a `quit`
/// command arrives. `scripts/e2e/ios-driver-start.sh` runs it; the regular gate skips this target.
///
/// The Mac reaches the port through usbmuxd over the cable, so the connection is loopback on the
/// phone and needs no Local Network permission. Both directions are signed with HMAC-SHA256 under
/// the token (`DriverServer`).
///
/// The app is never installed or launched here unless a `launch` command says so, so what the
/// app holds (the unlocked session, an open chat) survives between commands and between runs.
///
/// The port and the token come from the environment of the test runner (`TEST_RUNNER_` variables
/// of `xcodebuild`): `DRIVER_PORT` and `DRIVER_TOKEN`.
final class DeviceDriverTests: XCTestCase {
  /// The longest the loop may run: a long e2e night.
  private static let allowance: TimeInterval = 12 * 3600

  private let bundleID = "com.nyx.nyxchat"
  private var app: XCUIApplication!
  private var springboard: XCUIApplication!

  override func setUp() {
    continueAfterFailure = true
    executionTimeAllowance = Self.allowance
  }

  @MainActor
  func testDrive() throws {
    let env = ProcessInfo.processInfo.environment
    guard let port = env["DRIVER_PORT"].flatMap(UInt16.init), let token = env["DRIVER_TOKEN"],
      !token.isEmpty
    else {
      XCTFail("DRIVER_PORT and DRIVER_TOKEN must be set")
      return
    }
    addUIInterruptionMonitor(withDescription: "driver") { _ in false }
    app = XCUIApplication(bundleIdentifier: bundleID)
    springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")

    let server = try DriverServer(port: port, token: token)
    defer { server.stop() }
    while let job = server.next(timeout: Self.allowance) {
      let command = (try? JSONSerialization.jsonObject(with: job.command)) as? [String: Any]
      let name = command?["cmd"] as? String ?? ""
      let args = command?["args"] as? [String: Any] ?? [:]
      var result: [String: Any]
      let issues = IssueLog()
      do {
        result = try XCTExpectFailure("driver command", options: issues.options) {
          try run(name, args)
        }
      } catch {
        result = ["ok": false, "error": "\(error)"]
      }
      if let found = issues.take() {
        result["ok"] = false
        result["issues"] = found
      }
      server.reply(to: job, with: (try? JSONSerialization.data(withJSONObject: result)) ?? Data())
      if name == "quit" {
        Thread.sleep(forTimeInterval: 1)
        return
      }
    }
    XCTFail("No command for \(Self.allowance) s")
  }

  // MARK: - Commands

  @MainActor
  private func run(_ name: String, _ args: [String: Any]) throws -> [String: Any] {
    switch name {
    case "tree": return ["ok": true, "tree": try tree(args)]
    case "tap": return try tap(args)
    case "longPress": return try longPress(args)
    case "type": return try typeText(args)
    case "swipe": return try swipe(args)
    case "scroll": return try scroll(args)
    case "wait": return try wait(args)
    case "back": return back()
    case "activate":
      app.activate()
      return state()
    case "terminate":
      app.terminate()
      return state()
    case "launch":
      if let launchArguments = args["arguments"] as? [String] {
        app.launchArguments = launchArguments
      }
      app.launch()
      return state()
    case "home":
      XCUIDevice.shared.press(.home)
      return ["ok": true]
    case "alert": return try alert(args)
    case "screenshot": return screenshot()
    case "captured": return ["ok": true, "captured": UIScreen.main.isCaptured]
    case "ping", "quit": return ["ok": true]
    default: throw DriverError.unknownCommand(name)
    }
  }

  private func state() -> [String: Any] {
    ["ok": true, "state": Self.stateName(app.state)]
  }

  private static func stateName(_ state: XCUIApplication.State) -> String {
    switch state {
    case .notRunning: return "notRunning"
    case .runningBackgroundSuspended: return "backgroundSuspended"
    case .runningBackground: return "background"
    case .runningForeground: return "foreground"
    default: return "unknown"
    }
  }

  /// The element `args` names: by `id`, by exact `label`, or by a label that `contains` a text;
  /// `type` narrows it to one element type and `index` picks among several matches.
  private func element(_ args: [String: Any]) throws -> XCUIElement {
    let matches = try query(args)
    let index = args["index"] as? Int ?? 0
    return matches.element(boundBy: index)
  }

  private func query(_ args: [String: Any]) throws -> XCUIElementQuery {
    let kind = try (args["type"] as? String).map(Self.elementType) ?? .any
    let all = app.descendants(matching: kind)
    if let id = args["id"] as? String {
      return all.matching(identifier: id)
    }
    if let label = args["label"] as? String {
      return all.matching(NSPredicate(format: "label == %@", label))
    }
    if let text = args["contains"] as? String {
      return all.matching(NSPredicate(format: "label CONTAINS[c] %@", text))
    }
    throw DriverError.noTarget
  }

  private func hasTarget(_ args: [String: Any]) -> Bool {
    ["id", "label", "contains"].contains { args[$0] != nil }
  }

  /// Taps the element or the point of `args`; an element that is not hittable (covered, or off
  /// screen) is tapped at the centre of its frame.
  private func tap(_ args: [String: Any]) throws -> [String: Any] {
    if let x = number(args["x"]), let y = number(args["y"]) {
      point(x, y).tap()
      return ["ok": true]
    }
    let target = try found(args)
    if target.isHittable {
      target.tap()
      return ["ok": true, "hittable": true]
    }
    centre(of: target).tap()
    return ["ok": true, "hittable": false]
  }

  private func longPress(_ args: [String: Any]) throws -> [String: Any] {
    let duration = number(args["duration"]) ?? 1
    if let x = number(args["x"]), let y = number(args["y"]) {
      point(x, y).press(forDuration: duration)
    } else {
      centre(of: try found(args)).press(forDuration: duration)
    }
    return ["ok": true]
  }

  private func typeText(_ args: [String: Any]) throws -> [String: Any] {
    guard let text = args["text"] as? String else { throw DriverError.missing("text") }
    if hasTarget(args) { try found(args).tap() }
    let focused = app.descendants(matching: .any).matching(
      NSPredicate(format: "hasKeyboardFocus == true"))
    guard focused.element(boundBy: 0).exists else { throw DriverError.noFocus }
    app.typeText(text)
    return ["ok": true]
  }

  private func swipe(_ args: [String: Any]) throws -> [String: Any] {
    let direction = args["direction"] as? String ?? "up"
    let target = try hasTarget(args) ? found(args) : app!
    try Self.swipe(target, direction)
    return ["ok": true]
  }

  private static func swipe(_ target: XCUIElement, _ direction: String) throws {
    switch direction {
    case "up": target.swipeUp()
    case "down": target.swipeDown()
    case "left": target.swipeLeft()
    case "right": target.swipeRight()
    default: throw DriverError.missing("direction up|down|left|right")
    }
  }

  /// Swipes `container` (the app by default) in `direction` (up by default: it moves the content
  /// up) until the element is on screen, at most `max` times.
  private func scroll(_ args: [String: Any]) throws -> [String: Any] {
    let target = try element(args)
    let direction = args["direction"] as? String ?? "up"
    let limit = args["max"] as? Int ?? 10
    var container: XCUIElement = app
    if let id = args["container"] as? String { container = app.descendants(matching: .any)[id] }
    for step in 0...limit {
      if target.exists && target.isHittable { return ["ok": true, "swipes": step] }
      if step < limit { try Self.swipe(container, direction) }
    }
    return ["ok": false, "error": "not found after \(limit) swipes"]
  }

  private func wait(_ args: [String: Any]) throws -> [String: Any] {
    let timeout = number(args["timeout"]) ?? 10
    let target = try element(args)
    if args["gone"] as? Bool == true {
      let gone = XCTNSPredicateExpectation(
        predicate: NSPredicate(format: "exists == false"), object: target)
      let ok = XCTWaiter().wait(for: [gone], timeout: timeout) == .completed
      return ["ok": ok]
    }
    return ["ok": target.waitForExistence(timeout: timeout)]
  }

  /// The navigation bar's back button, or the edge swipe when the screen has none.
  private func back() -> [String: Any] {
    let button = app.navigationBars.buttons.element(boundBy: 0)
    if button.exists && button.isHittable {
      button.tap()
      return ["ok": true, "via": "button"]
    }
    let edge = app.coordinate(withNormalizedOffset: CGVector(dx: 0.001, dy: 0.5))
    let middle = app.coordinate(withNormalizedOffset: CGVector(dx: 0.7, dy: 0.5))
    edge.press(forDuration: 0.05, thenDragTo: middle)
    return ["ok": true, "via": "edgeSwipe"]
  }

  /// With `button`, taps that button (exact label, else a label that contains it) of the first
  /// system alert; without, lists the alerts.
  private func alert(_ args: [String: Any]) throws -> [String: Any] {
    let alerts = springboard.alerts
    if let name = args["button"] as? String {
      guard alerts.firstMatch.waitForExistence(timeout: number(args["timeout"]) ?? 5) else {
        return ["ok": false, "error": "no alert"]
      }
      let buttons = alerts.firstMatch.buttons
      let exact = buttons.matching(NSPredicate(format: "label == %@", name)).element(boundBy: 0)
      let target =
        exact.exists
        ? exact
        : buttons.matching(NSPredicate(format: "label CONTAINS[c] %@", name)).element(boundBy: 0)
      guard target.exists else { return ["ok": false, "error": "no such button"] }
      target.tap()
      reattach()
      return ["ok": true]
    }
    let listed = alerts.allElementsBoundByIndex.map { alert -> [String: Any] in
      [
        "title": alert.label,
        "buttons": alert.buttons.allElementsBoundByIndex.map { $0.label },
      ]
    }
    return ["ok": true, "alerts": listed]
  }

  /// Brings Nyx back in front after a system alert took the focus, when it is not there.
  private func reattach() {
    if app.state != .runningForeground {
      app.activate()
    }
  }

  /// The whole screen as a PNG, attached to the test (dropped when it passes) and returned as base64. The privacy
  /// cover (app in the background, scene captured) draws a plain screen; that answers "no".
  private func screenshot() -> [String: Any] {
    let shot = XCUIScreen.main.screenshot()
    let attachment = XCTAttachment(screenshot: shot)
    attachment.lifetime = .deleteOnSuccess
    add(attachment)
    guard !Self.isBlank(shot.image) else {
      return ["ok": true, "screenshot": "no", "reason": "blank, the privacy cover"]
    }
    return ["ok": true, "screenshot": "yes", "png": shot.pngRepresentation.base64EncodedString()]
  }

  /// Whether the picture is one flat colour once reduced to 16 x 16 pixels.
  private static func isBlank(_ image: UIImage) -> Bool {
    let side = 16
    var pixels = [UInt8](repeating: 0, count: side * side * 4)
    guard let cgImage = image.cgImage,
      let context = CGContext(
        data: &pixels, width: side, height: side, bitsPerComponent: 8, bytesPerRow: side * 4,
        space: CGColorSpaceCreateDeviceRGB(),
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
    else { return false }
    context.interpolationQuality = .low
    context.draw(cgImage, in: CGRect(x: 0, y: 0, width: side, height: side))
    var low = [UInt8](repeating: 255, count: 3)
    var high = [UInt8](repeating: 0, count: 3)
    for pixel in stride(from: 0, to: pixels.count, by: 4) {
      for channel in 0..<3 {
        low[channel] = min(low[channel], pixels[pixel + channel])
        high[channel] = max(high[channel], pixels[pixel + channel])
      }
    }
    return (0..<3).allSatisfy { high[$0] - low[$0] < 6 }
  }

  // MARK: - Tree

  /// The accessibility hierarchy, one line per element that has an identifier, a label or a
  /// value (plain containers are folded into their children): depth, type, id, label, value,
  /// frame and `H` when the element is hittable. Hittable is read off the snapshot (enabled, a
  /// frame that meets the screen), which costs no round trip per element; `tap` checks it exactly.
  @MainActor
  private func tree(_ args: [String: Any]) throws -> String {
    guard app.state != .notRunning else { throw DriverError.notRunning }
    let snapshot = try app.snapshot()
    let screen = snapshot.frame
    var lines: [String] = []
    func visit(_ node: XCUIElementSnapshot, depth: Int) {
      let named = !node.identifier.isEmpty || !node.label.isEmpty || node.value != nil
      var childDepth = depth
      if named {
        let frame = node.frame
        let hittable = node.isEnabled && !frame.isEmpty && frame.intersects(screen)
        var line = String(repeating: " ", count: depth) + Self.typeName(node.elementType)
        if !node.identifier.isEmpty { line += " id=\(node.identifier)" }
        if !node.label.isEmpty { line += " label=\(Self.quoted(node.label))" }
        if let value = node.value, "\(value)" != node.label, "\(value)" != "" {
          line += " value=\(Self.quoted("\(value)"))"
        }
        line += " [\(Int(frame.minX)),\(Int(frame.minY)),\(Int(frame.width)),\(Int(frame.height))]"
        if hittable { line += " H" }
        lines.append(line)
        childDepth += 1
      }
      for child in node.children { visit(child, depth: childDepth) }
    }
    visit(snapshot, depth: 0)
    return lines.joined(separator: "\n")
  }

  private static func quoted(_ text: String) -> String {
    let flat = text.replacingOccurrences(of: "\n", with: " ")
    return "\"\(flat.count > 120 ? String(flat.prefix(120)) + "..." : flat)\""
  }

  // MARK: - Helpers

  /// The element `args` names, once it exists; throws when it does not appear within `timeout`
  /// (2 s by default).
  private func found(_ args: [String: Any]) throws -> XCUIElement {
    let target = try element(args)
    guard target.waitForExistence(timeout: number(args["timeout"]) ?? 2) else {
      throw DriverError.notFound
    }
    return target
  }

  private func number(_ value: Any?) -> Double? {
    (value as? NSNumber)?.doubleValue
  }

  private func point(_ x: Double, _ y: Double) -> XCUICoordinate {
    app.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: x, dy: y))
  }

  private func centre(of target: XCUIElement) -> XCUICoordinate {
    let frame = target.frame
    return point(frame.midX, frame.midY)
  }

  private enum DriverError: Error, CustomStringConvertible {
    case unknownCommand(String)
    case noTarget
    case notFound
    case notRunning
    case noFocus
    case missing(String)

    var description: String {
      switch self {
      case .unknownCommand(let name): return "unknown command \(name)"
      case .noTarget: return "give id, label or contains"
      case .notFound: return "element not found"
      case .notRunning: return "the app is not running; send launch or activate"
      case .noFocus: return "nothing has keyboard focus (a system sheet in front?)"
      case .missing(let what): return "missing \(what)"
      }
    }
  }

  private static func elementType(_ name: String) throws -> XCUIElement.ElementType {
    guard let type = types[name.lowercased()] else {
      throw DriverError.missing("known type, not \(name)")
    }
    return type
  }

  private static let types: [String: XCUIElement.ElementType] = [
    "any": .any, "other": .other, "button": .button, "statictext": .staticText,
    "textfield": .textField, "securetextfield": .secureTextField, "textview": .textView,
    "switch": .switch, "image": .image, "cell": .cell, "table": .table, "list": .table,
    "collectionview": .collectionView, "scrollview": .scrollView, "navigationbar": .navigationBar,
    "tabbar": .tabBar, "alert": .alert, "sheet": .sheet, "link": .link, "slider": .slider,
    "toggle": .switch, "picker": .picker, "searchfield": .searchField, "window": .window,
    "application": .application,
  ]

  private static func typeName(_ type: XCUIElement.ElementType) -> String {
    types.first { $0.value == type && !["list", "toggle", "any"].contains($0.key) }?.key
      .capitalized ?? "Type\(type.rawValue)"
  }
}

/// One command from the Mac, held until the test's thread has run it.
nonisolated struct DriverJob: Sendable {
  let command: Data
  fileprivate let nonce: String
  fileprivate let connection: NWConnection
}

/// The phone end of the driver's channel: a TCP listener that takes one framed, signed command per
/// connection (4-byte big-endian length, then JSON `{ts, nonce, sig, body}`) and answers it the
/// same way (`{ts, sig, body}`). The token never travels. A request counts when its timestamp is
/// within 30 s, its nonce is new and its HMAC over method `CMD`, path `/`, timestamp, nonce and
/// the body's SHA-256 matches; anything else closes the connection unanswered. The answer is
/// signed over the request's nonce, so the Mac ignores one that was forged or replayed.
nonisolated final class DriverServer: @unchecked Sendable {
  private static let maxSkew = 30.0
  private static let maxFrame = 1 << 20

  private let key: SymmetricKey
  private let listener: NWListener
  private let queue = DispatchQueue(label: "nyx.driver")
  private let lock = NSLock()
  private let arrived = DispatchSemaphore(value: 0)
  private var jobs: [DriverJob] = []
  private var seen: [String: Date] = [:]

  init(port: UInt16, token: String) throws {
    key = SymmetricKey(data: Data(token.utf8))
    guard let port = NWEndpoint.Port(rawValue: port) else { throw URLError(.badURL) }
    // usbmux hands the phone's connections to the loopback; nothing on the network may reach it
    let parameters = NWParameters.tcp
    parameters.requiredInterfaceType = .loopback
    listener = try NWListener(using: parameters, on: port)
    listener.newConnectionHandler = { [unowned self] connection in
      connection.start(queue: queue)
      Self.readFrame(connection) { frame in
        guard let frame, let job = self.verified(frame, on: connection) else {
          connection.cancel()
          return
        }
        self.lock.withLock { self.jobs.append(job) }
        self.arrived.signal()
      }
    }
    listener.start(queue: queue)
  }

  func stop() { listener.cancel() }

  /// The next verified command, nil when none came within `timeout`.
  func next(timeout: TimeInterval) -> DriverJob? {
    guard arrived.wait(timeout: .now() + timeout) == .success else { return nil }
    return lock.withLock { jobs.removeFirst() }
  }

  func reply(to job: DriverJob, with body: Data) {
    let timestamp = String(Int(Date().timeIntervalSince1970))
    let envelope: [String: Any] = [
      "ts": timestamp,
      "sig": sign(["RES", job.nonce, "200", timestamp, Self.digest(body)]),
      "body": String(decoding: body, as: UTF8.self),
    ]
    guard let data = try? JSONSerialization.data(withJSONObject: envelope) else { return }
    var framed = Data()
    withUnsafeBytes(of: UInt32(data.count).bigEndian) { framed.append(contentsOf: $0) }
    framed.append(data)
    job.connection.send(
      content: framed, completion: .contentProcessed { _ in job.connection.cancel() })
  }

  private func verified(_ frame: Data, on connection: NWConnection) -> DriverJob? {
    guard let envelope = (try? JSONSerialization.jsonObject(with: frame)) as? [String: Any],
      let timestamp = envelope["ts"] as? String, let seconds = Double(timestamp),
      let nonce = envelope["nonce"] as? String, !nonce.isEmpty,
      let given = envelope["sig"] as? String, let text = envelope["body"] as? String,
      abs(Date().timeIntervalSince1970 - seconds) <= Self.maxSkew
    else { return nil }
    let body = Data(text.utf8)
    let expected = sign(["REQ", "CMD", "/", timestamp, nonce, Self.digest(body)])
    guard Self.constantTimeEqual(given, expected), isNew(nonce) else { return nil }
    return DriverJob(command: body, nonce: nonce, connection: connection)
  }

  private func isNew(_ nonce: String) -> Bool {
    lock.withLock {
      let now = Date()
      seen = seen.filter { now.timeIntervalSince($0.value) <= 2 * Self.maxSkew }
      return seen.updateValue(now, forKey: nonce) == nil
    }
  }

  private func sign(_ parts: [String]) -> String {
    let mac = HMAC<SHA256>.authenticationCode(
      for: Data(parts.joined(separator: "\n").utf8), using: key)
    return Self.hex(mac)
  }

  private static func digest(_ data: Data) -> String {
    hex(SHA256.hash(data: data))
  }

  private static func hex<Bytes: Sequence>(_ bytes: Bytes) -> String where Bytes.Element == UInt8 {
    bytes.map { String(format: "%02x", $0) }.joined()
  }

  private static func constantTimeEqual(_ left: String, _ right: String) -> Bool {
    let (a, b) = (Array(left.utf8), Array(right.utf8))
    guard a.count == b.count else { return false }
    return zip(a, b).reduce(0) { $0 | ($1.0 ^ $1.1) } == 0
  }

  /// One length-prefixed frame, nil when the peer closes or sends nonsense.
  private static func readFrame(_ connection: NWConnection, _ done: @escaping (Data?) -> Void) {
    connection.receive(minimumIncompleteLength: 4, maximumLength: 4) { head, _, _, _ in
      guard let head, head.count == 4 else { return done(nil) }
      let length = head.reduce(0) { $0 << 8 | Int($1) }
      guard length > 0, length <= maxFrame else { return done(nil) }
      connection.receive(minimumIncompleteLength: length, maximumLength: length) { body, _, _, _ in
        done(body)
      }
    }
  }
}

/// The XCTest issues one command raised. They are expected failures (the test goes on and the
/// Mac gets them with the result) so that a system sheet in the way ends one command, not the
/// run.
nonisolated final class IssueLog: @unchecked Sendable {
  private let lock = NSLock()
  private var found: [String] = []

  var options: XCTExpectedFailure.Options {
    let options = XCTExpectedFailure.Options()
    options.isStrict = false
    options.issueMatcher = { [self] issue in
      lock.withLock { found.append(String(issue.compactDescription.prefix(300))) }
      return true
    }
    return options
  }

  func take() -> [String]? {
    lock.withLock { found.isEmpty ? nil : found }
  }
}
