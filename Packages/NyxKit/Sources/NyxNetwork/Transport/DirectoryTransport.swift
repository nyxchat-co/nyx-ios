import Foundation

/// How the signed organisation directory and an organisation's logo reach the mediator
/// (`docs/protocols/whistles.md`, "Signed directory"): the port of nyx-android's
/// `DirectoryTransport`. The only implementation of the app, `TorDirectoryTransport`, goes through
/// Tor to the mediator's onion service; nothing here is the app's pinned clearnet session, so a
/// request that names an organisation, or the `GET /orgs/{id}` made just before a whistle opens,
/// never leaves from the phone's own address.
public protocol DirectoryTransport: Sendable {
  /// `GET path` (an absolute path, a query included) with `headers` added, and `read` run on the
  /// response while its body is still unread; the body's task is cancelled when `read` returns.
  /// Redirects are not followed, so a `3xx` is the response `read` sees. When Tor refuses the dial
  /// to every host, the hosts are tried again after a short pause, twice at most. Cancelling the
  /// caller cancels the call.
  ///
  /// - Throws: `DirectoryTorError` when Tor could not carry the request or kept refusing the
  ///   dial, `URLError` when no host answered, `CancellationError` when the caller was cancelled, and what `read` throws.
  func get<T>(
    path: String, headers: [String: String],
    read: (HTTPURLResponse, URLSession.AsyncBytes) async throws -> T
  ) async throws -> T
}

/// Tor could not carry a directory request: it did not become ready, or the build has no onion
/// host. The message is the reason only.
public struct DirectoryTorError: Error, Sendable, Equatable, CustomStringConvertible {
  public let reason: String

  public init(_ reason: String) {
    self.reason = reason
  }

  public var description: String { reason }
}
