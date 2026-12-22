import Foundation
import NyxFixtures
import Testing

@testable import NyxTor

/// `TorBridgeSetting` and `TorBridgePlan`: which lines and which transports each setting asks for,
/// and which pasted lines are refused. The port of nyx-android's `TorBridgesTest`.
@Suite
struct TorBridgesTests {
  private let builtin = ["Bridge snowflake 192.0.2.3:80 FP"]
  private let fp = String(repeating: "1", count: 40)

  private func parse(_ text: String) throws -> [String] {
    try TorBridgeSetting.Webtunnel.parse(text).lines
  }

  private func refused(_ text: String) -> Bool {
    do {
      _ = try TorBridgeSetting.Webtunnel.parse(text)
    } catch is InvalidBridgeLineError {
      return true
    } catch {}
    return false
  }

  @Test("none asks for no line and no transport")
  func none() throws {
    let plan = try TorBridgePlan.of(.none) { builtin }

    #expect(plan.bridgeLines.isEmpty)
    #expect(plan.transports.isEmpty)
  }

  @Test("snowflake asks for the built-in lines and the snowflake transport")
  func snowflake() throws {
    let plan = try TorBridgePlan.of(.snowflake) { builtin }

    #expect(plan.bridgeLines == builtin)
    #expect(plan.transports == ["snowflake"])
  }

  @Test(
    "webtunnel asks for the pasted lines and the webtunnel transport, and not for the built-in ones"
  )
  func webtunnel() throws {
    struct Asked: Error {}
    let setting = try TorBridgeSetting.Webtunnel.parse(OnionFixtures.webtunnelLine)

    let plan = try TorBridgePlan.of(.webtunnel(setting)) { throw Asked() }

    #expect(plan.bridgeLines == [OnionFixtures.webtunnelLine])
    #expect(plan.transports == ["webtunnel"])
  }

  @Test("an engine that cannot give the built-in lines fails the plan")
  func builtinFailure() {
    struct Failure: Error {}

    #expect(throws: Failure.self) { try TorBridgePlan.of(.snowflake) { throw Failure() } }
  }

  @Test("a webtunnel line may omit the Bridge word, and the case of it does not matter")
  func bridgeWordOptional() throws {
    let lines = try parse(
      "webtunnel 192.0.2.5:443 \(fp) url=https://a.invalid/x\nbridge webtunnel 192.0.2.6:443 \(fp) url=https://b.invalid/y"
    )

    #expect(lines.count == 2)
  }

  @Test("blank lines are skipped and each line is trimmed")
  func blanksAndTrim() throws {
    let lines = try parse("\n\n   Bridge webtunnel 192.0.2.5:443 \(fp)  \n\t\n")

    #expect(lines == ["Bridge webtunnel 192.0.2.5:443 \(fp)"])
  }

  @Test("lines end at LF, CR or CRLF")
  func lineEndings() throws {
    let line = "Bridge webtunnel 192.0.2.5:443 \(fp)"

    #expect(try parse("\(line)\r\n\(line)\r\(line)\n").count == 3)
  }

  @Test("a line of another transport is refused, obfs4 and meek included")
  func otherTransports() {
    for line in [
      "Bridge obfs4 192.0.2.5:443 \(fp) cert=x iat-mode=0", "obfs4 192.0.2.5:443 \(fp)",
      "Bridge meek_lite 192.0.2.5:443 \(fp) url=https://x.invalid/",
      "Bridge snowflake 192.0.2.5:443 \(fp)", "192.0.2.5:443 \(fp)", "Bridge 192.0.2.5:443 \(fp)",
      "Bridge", "webtunnels 192.0.2.5:443 \(fp)", "WebTunnel 192.0.2.5:443 \(fp)",
    ] {
      #expect(refused(line), "\(line.prefix(30))")
    }
  }

  @Test(
    "a webtunnel line needs a host and port and one RSA fingerprint, and takes an Ed25519 id and settings"
  )
  func completeLines() throws {
    let ed = String(repeating: "A", count: 43)
    for line in [
      "webtunnel 192.0.2.5:443 \(fp)",
      "webtunnel [2001:db8::1]:443 \(fp) url=https://a.invalid/x ver=0.0.3",
      "Bridge webtunnel example.invalid:443 $\(fp) \(ed) url=https://a.invalid/x",
      "webtunnel 192.0.2.5:443 \(String(repeating: "f", count: 40)) url=https://a.invalid/x",
      "webtunnel 192.0.2.5:443 \(fp) \(String(repeating: "a+/", count: 14))a",
    ] {
      #expect(try parse(line) == [line], "\(line.prefix(30))")
    }
  }

  @Test("a webtunnel line that is cut short, or has a malformed part, is refused")
  func cutShort() {
    for line in [
      "webtunnel", "Bridge webtunnel", "webtunnel 192.0.2.1:443", "webtunnel [2001:db8::1]:443",
      "webtunnel 192.0.2.1:443 url=https://a.invalid/x", "webtunnel 192.0.2.1 \(fp)",
      "webtunnel 192.0.2.1:0 \(fp)", "webtunnel 192.0.2.1:70000 \(fp)", "webtunnel :443 \(fp)",
      "webtunnel [2001:db8::1:443 \(fp)",
      "webtunnel 192.0.2.1:443 \(String(repeating: "1", count: 39))",
      "webtunnel 192.0.2.1:443 \(String(repeating: "g", count: 40))",
      "webtunnel 192.0.2.1:443 \(fp) \(fp)",
      "webtunnel 192.0.2.1:443 \(fp) \(String(repeating: "A", count: 43)) \(String(repeating: "B", count: 43))",
      "webtunnel 192.0.2.1:443 \(fp) \(String(repeating: "A", count: 42))",
      "webtunnel 192.0.2.1:443 \(fp) url=https://a.invalid/x stray",
      "webtunnel 192.0.2.1:443 \(fp) =novalue",
    ] {
      #expect(refused(line), "\(line.prefix(40))")
    }
  }

  @Test("a text with one refused line among good ones is refused whole")
  func oneBadLine() {
    #expect(refused("\(OnionFixtures.webtunnelLine)\nBridge obfs4 192.0.2.5:443 \(fp)"))
  }

  @Test("an empty text, control characters and non-ASCII are refused")
  func emptyAndControl() {
    for text in [
      "", "   \n  ", "Bridge webtunnel 192.0.2.5:443 \(fp)\u{0}",
      "Bridge webtunnel 192.0.2.5:443 \(fp)\u{1B}[0m", "Bridge webtunnel 192.0.2.5:443 \(fp) é",
      "Bridge webtunnel 192.0.2.5:443 \(fp)\u{2028}url=x",
    ] {
      #expect(refused(text), "\(text.prefix(12).debugDescription)")
    }
  }

  @Test(
    "the size limits of navia-tor hold, 32 lines and 4096 characters, and the one past each is refused"
  )
  func sizeLimits() throws {
    let line = "Bridge webtunnel 192.0.2.5:443 \(fp)"
    let thirtyTwo = Array(repeating: line, count: 32).joined(separator: "\n")
    let thirtyThree = Array(repeating: line, count: 33).joined(separator: "\n")
    #expect(try parse(thirtyTwo).count == 32)
    #expect(refused(thirtyThree))

    let padded = "\(line) url=" + String(repeating: "a", count: 4096 - line.count - " url=".count)
    #expect(padded.count == 4096)
    #expect(try parse(padded).count == 1)
    #expect(refused(padded + "a"))
  }

  @Test("a refusal never repeats the line")
  func refusalNamesNothing() throws {
    do {
      _ = try TorBridgeSetting.Webtunnel.parse("Bridge obfs4 198.51.100.77:443 SECRETFP")
      Issue.record("parsed")
    } catch let error as InvalidBridgeLineError {
      let text = "\(error) \(String(reflecting: error))"
      #expect(!text.contains("198.51.100.77"))
      #expect(!text.contains("SECRETFP"))
    }
  }

  @Test("the printed setting names a count, never a line")
  func printedSetting() throws {
    let setting = try TorBridgeSetting.Webtunnel.parse(OnionFixtures.webtunnelLine)
    var dumped = ""
    dump(setting, to: &dumped)

    #expect("\(TorBridgeSetting.webtunnel(setting))" == "webtunnel(lines=1)")
    #expect(!dumped.contains("192.0.2.5"))
  }
}
