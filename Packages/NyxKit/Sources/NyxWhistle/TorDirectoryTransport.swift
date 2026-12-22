import Foundation
import NyxAttachments
import NyxNetwork
import NyxOnion
import NyxTor

/// `DirectoryTransport` over `TorHttp`: the port of nyx-android's `TorDirectoryTransport`. On an
/// isolation key of its own (`isolationKey`) that no whistle shares, so the directory's circuits
/// are never the ones a whistle's frames use, and the organisation a device looks at is not seen
/// next to a whistle account. The request goes to `http://<onion host>`, the hosts in the order the
/// build lists them, and the next host is tried when one cannot be connected to. Every client rule
/// is `TorHttp`'s: remote DNS, no redirect, the fixed headers, only a baked onion host.
///
/// It asks Tor to start with the saved bridge choice, and to wake if it sleeps, and waits up to
/// `readyWait` for it to be ready: the directory is opened by a person on screen, which is one of
/// the cases that may start Tor. A request is made only when the list has to be fetched (an empty
/// cache, or one older than the revalidation window), so showing a list that is fresh asks nothing
/// of Tor.
public final class TorDirectoryTransport: DirectoryTransport, Sendable {
  /// The isolation key of every directory and logo request: one, shared by no whistle.
  public static let isolationKey = "nyx-directory"

  /// How long a request waits for Tor to bootstrap.
  public static let readyWait: Duration = .seconds(90)

  /// The pauses before the second and third pass over the hosts.
  static let retryPauses: [Duration] = [.seconds(2), .seconds(4)]

  private let newSender: @Sendable () async throws -> any BlobRequestSender
  private let onionHosts: OnionHosts
  private let torReady: @Sendable () async -> Bool
  private let retryPauses: [Duration]

  public convenience init(
    torHttp: TorHttp, onionHosts: OnionHosts, tor: any WhistleTor,
    bridges: @escaping @Sendable () async throws -> TorBridgeChoice
  ) {
    self.init(
      newSender: { TorBlobSender(session: try await torHttp.session(for: Self.isolationKey)) },
      onionHosts: onionHosts,
      torReady: {
        // An unreadable choice starts no Tor: it is not read as "no bridge"
        guard (try? await bridges()) != nil else { return false }
        return await Self.ready(tor, bridges: bridges, wait: Self.readyWait)
      })
  }

  init(
    newSender: @escaping @Sendable () async throws -> any BlobRequestSender,
    onionHosts: OnionHosts, torReady: @escaping @Sendable () async -> Bool,
    retryPauses: [Duration] = TorDirectoryTransport.retryPauses
  ) {
    self.newSender = newSender
    self.onionHosts = onionHosts
    self.torReady = torReady
    self.retryPauses = retryPauses
  }

  public func get<T>(
    path: String, headers: [String: String],
    read: (HTTPURLResponse, URLSession.AsyncBytes) async throws -> T
  ) async throws -> T {
    guard !onionHosts.isEmpty else { throw DirectoryTorError("No onion host") }
    guard await torReady() else {
      try Task.checkCancellation()
      throw DirectoryTorError("Tor is not ready")
    }
    let sender: any BlobRequestSender
    do {
      sender = try await newSender()
    } catch is TorNotRunningError {
      throw DirectoryTorError("Tor is not running")
    } catch let error as TorEngineError {
      throw DirectoryTorError("Tor refused a port (\(error.code))")
    }
    var failure: (any Error)?
    for pause in [.zero] + retryPauses {
      try await Task.sleep(for: pause)
      for host in onionHosts.hosts {
        guard let url = URL(string: "http://\(host)\(path)") else {
          throw DirectoryTorError("The path is not a URL")
        }
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        for (name, value) in headers { request.setValue(value, forHTTPHeaderField: name) }
        do {
          let (body, response) = try await sender.start(request)
          defer { body.task.cancel() }
          return try await read(response, body)
        } catch let error as URLError {
          // A cancelled call fails as a URLError: it ends the request, it does not move on to the
          // next host
          try Task.checkCancellation()
          failure = error
        } catch let error as OnionDialRefusedError {
          failure = error
        }
      }
      // Network.framework reports a SOCKS dial that Tor refused (status 4) as .badURL, which is
      // worth another pass: the first dial of an onion service after a long idle often fails
      guard (failure as? URLError)?.code == .badURL else { break }
    }
    if (failure as? URLError)?.code == .badURL {
      throw DirectoryTorError("Tor could not reach the onion service")
    }
    throw failure ?? DirectoryTorError("No onion host answered")
  }

  /// Whether Tor is ready within `wait`, asking it to run first. The directory's own hold is kept
  /// until the session ends: the Tor screen's release never stops a list that is being fetched.
  /// With the bridges the person chose, as every other start: a client that runs with them is not
  /// restarted.
  static func ready(
    _ tor: any WhistleTor, bridges: @Sendable () async throws -> TorBridgeChoice, wait: Duration
  ) async -> Bool {
    _ = try? await tor.start(choice: bridges, hold: .directory)
    await tor.setDormant(false)
    return await withTaskGroup(of: Bool.self) { group in
      group.addTask {
        for await status in tor.statusUpdates() where status == .ready { return true }
        return false
      }
      group.addTask {
        try? await Task.sleep(for: wait)
        return false
      }
      let first = await group.next() ?? false
      group.cancelAll()
      return first
    }
  }
}
