import Foundation
import NyxNetwork
import os

/// A `DirectoryTransport` that stands in for the onion service: `GET <base><path>` on `session`,
/// which must not follow a redirect, as no Tor session does (`RedirectRefusal`). `paths` records
/// what was asked for. `base` is read at each request, as a test's server learns its port only when
/// it starts. The port of nyx-android's `LocalDirectoryTransport`.
public final class LocalDirectoryTransport: DirectoryTransport {
  private let base: @Sendable () -> String
  private let session: URLSession
  private let asked = OSAllocatedUnfairLock(initialState: [String]())

  public init(
    base: @escaping @Sendable () -> String,
    session: URLSession = URLSession(
      configuration: .ephemeral, delegate: RedirectRefusal(), delegateQueue: nil)
  ) {
    self.base = base
    self.session = session
  }

  /// The paths asked for, in order.
  public var paths: [String] { asked.withLock { $0 } }

  public func get<T>(
    path: String, headers: [String: String],
    read: (HTTPURLResponse, URLSession.AsyncBytes) async throws -> T
  ) async throws -> T {
    asked.withLock { $0.append(path) }
    guard let url = URL(string: base() + path) else { throw URLError(.badURL) }
    var request = URLRequest(url: url)
    request.httpMethod = "GET"
    for (name, value) in headers { request.setValue(value, forHTTPHeaderField: name) }
    let (body, response) = try await session.bytes(for: request)
    defer { body.task.cancel() }
    guard let response = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
    return try await read(response, body)
  }
}

/// The delegate of a session that answers every redirect with none, so its `3xx` is the response.
public final class RedirectRefusal: NSObject, URLSessionTaskDelegate, Sendable {
  public func urlSession(
    _ session: URLSession, task: URLSessionTask,
    willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
    completionHandler: @escaping @Sendable (URLRequest?) -> Void
  ) {
    completionHandler(nil)
  }
}
