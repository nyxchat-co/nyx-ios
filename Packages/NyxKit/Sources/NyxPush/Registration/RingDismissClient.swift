import Foundation
import NyxDomain
import NyxFoundation
import NyxNetwork
import NyxPushCore

/// Posts the dismiss of a declined ring to the mediator (`docs/protocols/calls.md`, "Ring
/// dismiss"): one `POST /ring/v1/dismiss` whose body is the token in base64url without padding,
/// and nothing else that names the phone. The port of nyx-android's `RingDismissClient`.
///
/// It runs on a locked phone: it reads the level and the push state, which are readable there, and
/// opens no key, database or socket. It posts only while the level is positively Standard, since the
/// request shows the mediator this phone's address, and a raise cancels a post under way. It has a
/// session of its own, pinned, with no redirect, cookie or cache, gives up after `timeout`, never
/// asks twice and reads no answer.
public final class RingDismissClient: RingDismisser {
  static let path = "/ring/v1/dismiss"
  static let timeout = Duration.seconds(4)

  private let route: MediatorRouteStore
  private let store: PushStateStore
  private let origin: @Sendable () -> String?
  private let pinning: ServerTrustPinning
  private let requiresPinnedHost: Bool
  private let inBackgroundTime: @Sendable (@Sendable () async -> Void) async -> Void
  private let log = NyxLog(.push)

  /// The client of the app: `origin` is the mediator's clearnet origin, and `inBackgroundTime`
  /// runs the post to its end though the app is on its way to the background.
  public convenience init(
    route: MediatorRouteStore, store: PushStateStore, origin: @escaping @Sendable () -> String?,
    inBackgroundTime: @escaping @Sendable (@Sendable () async -> Void) async -> Void
  ) {
    self.init(
      route: route, store: store, origin: origin, pinning: ServerTrustPinning(),
      requiresPinnedHost: true, inBackgroundTime: inBackgroundTime)
  }

  /// `requiresPinnedHost` false is for the tests' loopback server, which speaks plain HTTP.
  init(
    route: MediatorRouteStore, store: PushStateStore, origin: @escaping @Sendable () -> String?,
    pinning: ServerTrustPinning, requiresPinnedHost: Bool,
    inBackgroundTime: @escaping @Sendable (@Sendable () async -> Void) async -> Void
  ) {
    self.route = route
    self.store = store
    self.origin = origin
    self.pinning = pinning
    self.requiresPinnedHost = requiresPinnedHost
    self.inBackgroundTime = inBackgroundTime
  }

  public func dismiss(_ token: DismissToken) async {
    defer { token.wipe() }
    // A raise of the level that starts meanwhile cancels the post
    await inBackgroundTime { await self.route.whileDirect { await self.post(token) } }
  }

  /// Whether this install is registered for pushes, with no logout or withdrawal owed. That the
  /// level is Standard, which shows the mediator this phone's address, is the route store's to say.
  private func isRegistered() -> Bool {
    let state = store.read()
    return !state.pendingLogoutCleanUp && !state.pendingUnregister
      && (state.currentKey != nil || state.voip?.key != nil)
  }

  private func endpoint() -> URL? {
    guard let origin = origin(), let url = URL(string: origin + Self.path) else { return nil }
    guard requiresPinnedHost else { return url }
    guard url.scheme == "https", let host = url.host(percentEncoded: true),
      !pinning.pinner.findMatchingPins(host).isEmpty
    else { return nil }
    return url
  }

  private func post(_ token: DismissToken) async {
    guard isRegistered(), let url = endpoint(),
      var body = token.withBytes({ Data(Base64Url.encode(Data($0)).utf8) })
    else { return }
    defer { body.resetBytes(in: 0..<body.count) }
    var request = URLRequest(url: url)
    request.httpMethod = "POST"
    // Empty, or the system adds the phone's languages
    request.setValue("", forHTTPHeaderField: "Accept-Language")
    let session = PinnedSession(pinning: pinning, endingAfter: Self.timeout)
    defer { session.invalidate() }
    do {
      _ = try await session.session.upload(for: request, from: body)
    } catch {
      log.debug("Ring dismiss not delivered: \(errorTypeName(error))")
    }
  }
}
