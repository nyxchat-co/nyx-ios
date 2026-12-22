import Testing

@testable import NyxData

/// Where a link preview may start and be redirected to: https, 443, a named host. Nyx-android's
/// `LinkUrlPolicyTest`, with the address spellings run through `LinkURL`.
@Suite
struct LinkUrlPolicyTests {
  private let policy = LinkUrlPolicy()

  private func allows(_ url: String) -> Bool {
    guard let parsed = LinkURL(url) else { return false }
    return policy.allows(parsed)
  }

  @Test("allows an https host on 443")
  func allowsAnHttpsHostOn443() {
    #expect(allows("https://example.org/a?b=c"))
    #expect(allows("https://sub.example.co.uk:443/"))
  }

  @Test("refuses http, another port and user info")
  func refusesHttpAnotherPortAndUserInfo() {
    #expect(!allows("http://example.org/"))
    #expect(!allows("https://example.org:8443/"))
    #expect(!allows("https://user@example.org/"))
    #expect(!allows("https://user:pw@example.org/"))
  }

  @Test("refuses every spelling of an address")
  func refusesEverySpellingOfAnAddress() {
    for url in [
      "https://127.0.0.1/", "https://2130706433/", "https://0x7f.1/", "https://0177.0.0.1/",
      "https://10.0.0.1/", "https://[::1]/", "https://[2001:db8::1]/",
      "https://[::ffff:127.0.0.1]/", "https://8.8.8.8/",
    ] {
      #expect(!allows(url), "\(url) should be refused")
    }
  }

  @Test("refuses a name with no dot")
  func refusesANameWithNoDot() {
    #expect(!allows("https://localhost/"))
    #expect(!allows("https://intranet/"))
  }

  @Test("a name with a trailing dot is refused, a spelling no link needs")
  func aTrailingDotIsRefused() {
    #expect(!allows("https://example.org./"))
  }

  @Test("the test policy takes one port and a single-label host, and nothing else")
  func theTestPolicyTakesOnePortAndASingleLabelHost() throws {
    let local = LinkUrlPolicy(port: 8443, allowSingleLabelHost: true)

    #expect(local.allows(try #require(LinkURL("https://localhost:8443/"))))
    #expect(!local.allows(try #require(LinkURL("https://localhost:443/"))))
    #expect(!local.allows(try #require(LinkURL("https://127.0.0.1:8443/"))))
    #expect(!local.allows(try #require(LinkURL("http://localhost:8443/"))))
  }
}

/// `LinkURL`, which stands where OkHttp's `HttpUrl` does.
@Suite
struct LinkURLTests {
  @Test("reads the parts of a URL, a default port and the request target")
  func readsTheParts() throws {
    let url = try #require(LinkURL("HTTPS://Example.ORG/a/b?x=1#frag"))

    #expect(url.scheme == "https")
    #expect(url.host == "example.org")
    #expect(url.port == 443)
    #expect(url.path == "/a/b")
    #expect(url.query == "x=1")
    #expect(url.requestTarget == "/a/b?x=1")
  }

  @Test("an empty path is a slash")
  func anEmptyPathIsASlash() throws {
    #expect(try #require(LinkURL("https://example.org")).requestTarget == "/")
  }

  @Test("what OkHttp would read but a link never is, is not read")
  func refusesWhatALinkNeverIs() {
    for text in [
      "https:/example.org/", "example.org", "https://", "https:///a", "https://exa%6Dple.org/",
      "https://exa mple.org/", "https://example.org:0/", "https://example.org:99999/",
      "https://example.org:/", "ftp://example.org/", "https://exa$mple.org/",
    ] {
      #expect(LinkURL(text) == nil, "\(text)")
    }
  }

  @Test("a backslash ends the authority, as it does for a browser")
  func aBackslashEndsTheAuthority() throws {
    let url = try #require(LinkURL("https://evil.example\\@bank.example/x"))

    #expect(url.host == "evil.example")
  }

  @Test("a host with non-ASCII letters is read in its punycode form")
  func anInternationalHostIsPunycode() throws {
    let url = try #require(LinkURL("https://\u{0430}pple.com/login"))

    #expect(url.host == "xn--pple-43d.com")
  }

  @Test("resolves a relative location against the URL it came from")
  func resolvesARelativeLocation() throws {
    let base = try #require(LinkURL("https://example.org/a/b?q=1"))

    #expect(base.resolve("/c")?.requestTarget == "/c")
    #expect(base.resolve("d")?.requestTarget == "/a/d")
    #expect(base.resolve("https://other.example/x")?.host == "other.example")
    #expect(base.resolve("//other.example/x")?.host == "other.example")
    #expect(base.resolve("./d/e")?.requestTarget == "/a/d/e")
    #expect(base.resolve("../d")?.requestTarget == "/d")
    #expect(base.resolve("../../../d")?.requestTarget == "/d")
    #expect(base.resolve("?z=2")?.requestTarget == "/a/b?z=2")
    #expect(base.resolve("")?.requestTarget == "/a/b?q=1")
    #expect(base.resolve("d#frag")?.requestTarget == "/a/d")
    #expect(base.resolve("javascript:alert(1)") == nil)
    #expect(base.resolve("ftp://example.org/") == nil)
  }

  @Test("a relative location keeps the host, the port and the scheme of the URL it came from")
  func aRelativeLocationKeepsTheAuthority() throws {
    let base = try #require(LinkURL("https://example.org:8443/a/b"))

    let resolved = try #require(base.resolve("/c"))

    #expect(resolved.host == "example.org")
    #expect(resolved.port == 8443)
    #expect(resolved.scheme == "https")
  }
}
