import Testing

@testable import NyxProtocol

/// The raw components of `JavaURI`, which `BlobUrlPolicy` compares a blob grant's URL by:
/// `getRawAuthority()`, `getRawPath()`, `getRawQuery()` and `getRawFragment()` of
/// `java.net.URI`, each as written. The parse rules themselves are `MediatorOriginTests`'.
struct JavaURITests {
  @Test("keeps each component of a hierarchical URI as written")
  func rawComponents() throws {
    let uri = try JavaURI("https://user:pw@Host.Example:8443/a/b%20c?q=1&r=%27#frag%2F")

    #expect(uri.scheme == "https")
    #expect(uri.host == "Host.Example")
    #expect(uri.port == 8443)
    #expect(uri.rawAuthority == "user:pw@Host.Example:8443")
    #expect(uri.rawPath == "/a/b%20c")
    #expect(uri.rawQuery == "q=1&r=%27")
    #expect(uri.rawFragment == "frag%2F")
  }

  @Test("has an empty path, and no query or fragment, where the URI writes none")
  func absentComponents() throws {
    let bare = try JavaURI("https://h")
    #expect(bare.rawAuthority == "h")
    #expect(bare.rawPath == "")
    #expect(bare.rawQuery == nil)
    #expect(bare.rawFragment == nil)

    let marks = try JavaURI("https://h?#")
    #expect(marks.rawPath == "")
    #expect(marks.rawQuery == "")
    #expect(marks.rawFragment == "")
  }

  @Test("has no authority for an empty one, and no path for an opaque URI")
  func emptyAuthorityAndOpaque() throws {
    let empty = try JavaURI("https:///upload/x")
    #expect(empty.rawAuthority == nil)
    #expect(empty.host == nil)
    #expect(empty.rawPath == "/upload/x")

    let opaque = try JavaURI("mailto:a@b")
    #expect(opaque.scheme == "mailto")
    #expect(opaque.rawAuthority == nil)
    #expect(opaque.rawPath == nil)
  }

  @Test("keeps a registry-based authority, which has no host")
  func registryAuthority() throws {
    let uri = try JavaURI("https://a!b/x")

    #expect(uri.host == nil)
    #expect(uri.port == -1)
    #expect(uri.rawAuthority == "a!b")
    #expect(uri.rawPath == "/x")
  }

  @Test("keeps a relative reference's path and query")
  func relativeReference() throws {
    let uri = try JavaURI("/blob/v1/x?y=1")

    #expect(uri.scheme == nil)
    #expect(uri.rawAuthority == nil)
    #expect(uri.rawPath == "/blob/v1/x")
    #expect(uri.rawQuery == "y=1")
  }

  @Test("throws for a backslash, as java.net.URI does")
  func backslash() {
    #expect(throws: JavaURI.Failure.self) { try JavaURI("https://h/upload\\storage") }
  }
}
