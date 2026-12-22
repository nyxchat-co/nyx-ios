import Foundation
import NyxFoundation
import NyxTestSupport
import Testing

@testable import NyxNetwork

/// The port of nyx-android's `MediatorDialPolicyTest`: the socket is dialled only over `wss`, at a
/// host a pin names, with the pins the app really ships for the mediator. The policy is
/// `PinnedSession.refusal(for:)`, over the session's own pinner.
///
/// A URL that does not parse, or is blank, may never reach iOS's policy, which takes a `URL`; the
/// ones that parse with no scheme or no host are refused.
struct MediatorDialPolicyTests {
  /// The app's own session, over the pins the app ships.
  private let shipped = PinnedSession(gate: ClearnetGate(torRoute: { false }))

  private func refusal(_ text: String, of session: PinnedSession? = nil) throws -> String? {
    (session ?? shipped).refusal(for: try #require(URL(string: text)))
  }

  @Test("should allow the mediator over wss with the pins the app ships")
  func allowsTheMediatorOverWss() throws {
    defer { shipped.invalidate() }

    #expect(try refusal("wss://mediator.nyxchat.co/ws") == nil)
    #expect(try refusal("WSS://MEDIATOR.nyxchat.co:443/ws") == nil)
  }

  @Test("should refuse the mediator over ws, pinned host or not")
  func refusesTheMediatorOverWs() throws {
    defer { shipped.invalidate() }

    #expect(try refusal("ws://mediator.nyxchat.co/ws") == "not a wss URL")
    #expect(try refusal("https://mediator.nyxchat.co/ws") == "not a wss URL")
  }

  @Test("should refuse a host no pin names")
  func refusesAnUnpinnedHost() throws {
    defer { shipped.invalidate() }

    for text in [
      "wss://other.example/ws",
      "wss://evil-mediator.nyxchat.co/ws",
      "wss://mediator.nyxchat.co.evil.example/ws",
      "wss://sub.mediator.nyxchat.co/ws",
      "wss://10.0.2.2:8080/ws",
    ] {
      #expect(try refusal(text) == "no pin names it", "\(text)")
    }
  }

  @Test("should refuse the mediator when the client holds no pins at all")
  func refusesWhenNoPinsAreHeld() throws {
    let sink = RecordingLogSink()
    let log = sink.log(.network)
    let bare = PinnedSession(
      pinning: ServerTrustPinning(pinner: CertificatePinner(), log: log),
      configuration: NetworkConfig.sessionConfiguration(userAgent: "Nyx-iOS/test"),
      requiresPinnedHost: true, log: log)
    defer { bare.invalidate() }

    #expect(try refusal("wss://mediator.nyxchat.co/ws", of: bare) == "no pin names it")
  }

  @Test("should refuse a URL that does not parse, or is blank, or names no host")
  func refusesAUrlThatIsNotOne() throws {
    defer { shipped.invalidate() }

    // iOS takes a URL: a text that makes none never reaches the policy, and one that makes a
    // URL with no scheme is refused
    for text in ["", "   ", "not a url"] {
      guard let url = URL(string: text) else { continue }
      #expect(shipped.refusal(for: url) == "not a wss URL", "'\(text)'")
    }
    #expect(try refusal("wss://") == "no pin names it")
    #expect(try refusal("mediator.nyxchat.co") == "not a wss URL")
  }

  @Test("should not put the path or the query of the URL in the reason")
  func reasonLeaksNothing() throws {
    defer { shipped.invalidate() }

    let reason = try #require(try refusal("wss://other.example/ws?token=secret"))

    #expect(!reason.contains("secret"))
    #expect(!reason.contains("token"))
  }
}
