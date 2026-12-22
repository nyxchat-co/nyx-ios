import Testing

@testable import NyxProtocol

/// `MediatorOrigin`: the port of nyx-android's `MediatorOriginTest`, then the
/// `java.net.URI` rules of Android's libcore that the Swift port follows.
///
/// The directory and every organisation logo are fetched from whatever this returns, so a wrong
/// answer means requests leaving the certificate-pinned host. Cheap to test, expensive to get
/// wrong.
struct MediatorOriginTests {
  @Test(
    "should map a WebSocket URL to the origin of its host",
    arguments: [
      // Secure maps to https, plaintext to http
      ("wss://mediator.example.org/ws", "https://mediator.example.org"),
      ("ws://10.0.2.2:8080/ws", "http://10.0.2.2:8080"),
      // An explicit port stays
      ("wss://mediator.example.org:8443/ws", "https://mediator.example.org:8443"),
      // The path and query go, so the origin is never a socket endpoint
      (
        "wss://mediator.example.org/some/deep/ws?token=x", "https://mediator.example.org"
      ),
      // An https URL stays, and surrounding whitespace is tolerated
      ("https://mediator.example.org/ws", "https://mediator.example.org"),
      ("  wss://mediator.example.org/ws  ", "https://mediator.example.org"),
    ]
  )
  func mapsToAnOrigin(url: String, origin: String) throws {
    #expect(try MediatorOrigin.fromWebSocketUrl(url) == origin)
  }

  @Test("should reject a blank URL")
  func rejectsBlank() {
    #expect(throws: MediatorOriginError.notConfigured) {
      try MediatorOrigin.fromWebSocketUrl("   ")
    }
  }

  @Test("should reject a scheme that is not a WebSocket or HTTP one")
  func rejectsOtherSchemes() {
    #expect(throws: MediatorOriginError.unsupportedScheme) {
      try MediatorOrigin.fromWebSocketUrl("ftp://mediator.example.org/ws")
    }
  }

  @Test("should reject a URL with no host")
  func rejectsNoHost() {
    #expect(throws: MediatorOriginError.noHost) { try MediatorOrigin.fromWebSocketUrl("wss:///ws") }
  }

  // MARK: - java.net.URI as Android's libcore parses it

  @Test(
    "resolves the host and port java.net.URI reads",
    arguments: [
      // The scheme in any case, the host as written
      ("WSS://Mediator.Example.ORG/ws", "https://Mediator.Example.ORG"),
      // An IPv6 literal keeps its brackets, so the origin stays a valid URL
      ("wss://[::1]:8443/ws", "https://[::1]:8443"),
      ("ws://[2001:db8::7]/ws", "http://[2001:db8::7]"),
      ("wss://[::ffff:10.0.2.2]/ws", "https://[::ffff:10.0.2.2]"),
      // User info is dropped
      ("wss://user:pass@mediator.example.org/ws", "https://mediator.example.org"),
      // An empty port is no port, and a port is an int as parseInt reads it
      ("wss://mediator.example.org:/ws", "https://mediator.example.org"),
      ("wss://mediator.example.org:08443/ws", "https://mediator.example.org:8443"),
      // Android's libcore takes an underscore in a host name, where the JDK does not
      ("wss://my_mediator.example.org/ws", "https://my_mediator.example.org"),
      // No path at all, a fragment, a trailing dot
      ("wss://mediator.example.org", "https://mediator.example.org"),
      ("wss://mediator.example.org/ws#x", "https://mediator.example.org"),
      ("wss://mediator.example.org./ws", "https://mediator.example.org."),
    ]
  )
  func resolvesAsJavaURIDoes(url: String, origin: String) throws {
    #expect(try MediatorOrigin.fromWebSocketUrl(url) == origin)
  }

  @Test(
    "has no host where java.net.URI reads a registry name",
    arguments: [
      // Not a host name, but registry-name characters only
      "wss://a!b/ws",
      // A label that ends in a dash
      "wss://mediator-.example.org/ws",
      // A last label that starts with a digit
      "wss://mediator.9example/ws",
      // A port beyond an int fails the server parse, and `:` is a registry-name character
      "wss://mediator.example.org:99999999999/ws",
    ]
  )
  func hasNoHostForRegistryNames(url: String) {
    #expect(throws: MediatorOriginError.noHost) { try MediatorOrigin.fromWebSocketUrl(url) }
  }

  @Test(
    "fails where java.net.URI throws",
    arguments: [
      // A space, a malformed escape, an unclosed or malformed IPv6 literal, a bad scheme name
      "wss://mediator example.org/ws",
      "wss://mediator.example.org/w s",
      "wss://medi%zzator.example.org/ws",
      "wss://[::1/ws",
      "wss://[1:2:3]/ws",
      "wss://[::1]x/ws",
      "w$s://mediator.example.org/ws",
      ":mediator.example.org",
      "wss://",
      // An IPv6 literal whose hex group is too long
      "wss://[::99999]/ws",
      // An IPv4 part of an IPv6 literal beyond an int: Android's parser throws
      // NumberFormatException
      "wss://[::1.2.3.99999999999]/ws",
    ]
  )
  func failsWhereJavaURIThrows(url: String) {
    #expect(throws: MediatorOriginError.notAValidURI) { try MediatorOrigin.fromWebSocketUrl(url) }
  }

  @Test("refuses a URI with no scheme or an opaque one")
  func refusesSchemelessAndOpaqueURIs() {
    #expect(throws: MediatorOriginError.unsupportedScheme) {
      try MediatorOrigin.fromWebSocketUrl("//mediator.example.org/ws")
    }
    #expect(throws: MediatorOriginError.noHost) {
      try MediatorOrigin.fromWebSocketUrl("wss:mediator.example.org")
    }
  }

  @Test("trims Kotlin's whitespace, the no-break and ideographic spaces included")
  func trimsKotlinWhitespace() throws {
    #expect(
      try MediatorOrigin.fromWebSocketUrl("\u{A0}\u{3000}wss://mediator.example.org/ws\n")
        == "https://mediator.example.org")
    #expect(throws: MediatorOriginError.notConfigured) {
      try MediatorOrigin.fromWebSocketUrl("\u{2028}\u{1F}")
    }
  }

  @Test("writes Android's message for each refusal")
  func writesAndroidsMessages() {
    #expect(MediatorOriginError.notConfigured.description == "WebSocket URL is not configured")
    #expect(MediatorOriginError.notAValidURI.description == "WebSocket URL is not a valid URI")
    #expect(MediatorOriginError.unsupportedScheme.description == "Unsupported WebSocket scheme")
    #expect(MediatorOriginError.noHost.description == "WebSocket URL has no host")
  }

  // MARK: matches

  @Test("an endpoint matches the origin of the same scheme, host and port")
  func matchesTheSameOrigin() {
    #expect(
      MediatorOrigin.matches(
        "https://mediator.example.org", origin: "https://mediator.example.org"))
    #expect(
      MediatorOrigin.matches(
        "https://mediator.example.org:8443", origin: "https://mediator.example.org:8443"))
  }

  @Test(
    "a default port written out or left off matches alike, and case and a lone slash do not matter")
  func defaultPortsAndCase() {
    let origin = "https://mediator.example.org"
    #expect(MediatorOrigin.matches("https://mediator.example.org:443", origin: origin))
    #expect(MediatorOrigin.matches("https://mediator.example.org", origin: "\(origin):443"))
    #expect(
      MediatorOrigin.matches(
        "http://mediator.example.org:80", origin: "http://mediator.example.org"))
    #expect(MediatorOrigin.matches("HTTPS://Mediator.Example.ORG/", origin: origin))
  }

  @Test("a different scheme, host or port does not match")
  func differentOrigins() {
    let origin = "https://mediator.example.org"
    #expect(!MediatorOrigin.matches("http://mediator.example.org", origin: origin))
    #expect(!MediatorOrigin.matches("https://evil.example.org", origin: origin))
    #expect(!MediatorOrigin.matches("https://mediator.example.org.evil.org", origin: origin))
    #expect(!MediatorOrigin.matches("https://mediator.example.org:8443", origin: origin))
    #expect(!MediatorOrigin.matches("ws://mediator.example.org", origin: origin))
    #expect(!MediatorOrigin.matches("wss://mediator.example.org:8443/ws", origin: origin))
    #expect(!MediatorOrigin.matches("ftp://mediator.example.org", origin: origin))
  }

  @Test("the endpoint form the organisation gateway writes matches the build's origin")
  func gatewayEndpointForm() throws {
    // GATEWAY_SERVICE_ENDPOINT_URI defaults to the mediator's socket URL, wss://host/ws
    let origin = try MediatorOrigin.fromWebSocketUrl("wss://mediator.example.org/ws")
    #expect(MediatorOrigin.matches("wss://mediator.example.org/ws", origin: origin))
    #expect(MediatorOrigin.matches("wss://mediator.example.org:443/ws", origin: origin))
    #expect(MediatorOrigin.matches("https://mediator.example.org/ws", origin: origin))
    #expect(MediatorOrigin.matches("https://mediator.example.org", origin: origin))
    let local = try MediatorOrigin.fromWebSocketUrl("ws://10.0.2.2:8080/ws")
    #expect(MediatorOrigin.matches("ws://10.0.2.2:8080/ws", origin: local))
    #expect(!MediatorOrigin.matches("wss://10.0.2.2:8080/ws", origin: local))
  }

  @Test("an endpoint with a query, fragment or user info is not an origin")
  func queryFragmentAndUserInfo() {
    let origin = "https://mediator.example.org"
    #expect(!MediatorOrigin.matches("https://mediator.example.org?x=1", origin: origin))
    #expect(!MediatorOrigin.matches("https://mediator.example.org#frag", origin: origin))
    #expect(!MediatorOrigin.matches("https://user@mediator.example.org", origin: origin))
    #expect(!MediatorOrigin.matches("https://mediator.example.org@evil.org", origin: origin))
  }

  @Test("nothing matches a nil origin, and text that is not a URI matches nothing")
  func nilOriginAndNonURIs() {
    #expect(!MediatorOrigin.matches("https://mediator.example.org", origin: nil))
    #expect(!MediatorOrigin.matches("not a uri", origin: "https://mediator.example.org"))
    #expect(!MediatorOrigin.matches("", origin: "https://mediator.example.org"))
    #expect(!MediatorOrigin.matches("https://mediator.example.org", origin: ""))
  }
}
