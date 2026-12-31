import Foundation
import NyxNavia
import NyxPushCore
import PushKit

/// The PushKit side of rings (`docs/protocols/calls.md`): registers for VoIP pushes and hands every
/// one to `RingPushHandler`.
///
/// iOS terminates an app that is woken by a VoIP push and does not report a call to CallKit
/// before the delegate's completion runs, so the completion is called only after the handler has
/// reported (and, for anything that is not a ring, ended) the call. The registry must exist from
/// launch: PushKit delivers a push only to a registry created in the woken process.
///
/// A real VoIP push needs a signed build with the push entitlement; the logic is exercised
/// through `RingPushHandler` with a fake reporter.
public final class VoipPushRegistry: NSObject, PKPushRegistryDelegate, @unchecked Sendable {
  private let registry: PKPushRegistry
  private let handler: RingPushHandler
  private let onToken: @Sendable (String?) -> Void

  /// - Parameter allowed: whether the privacy level lets Apple's push service wake the phone, or
  ///   nil while that is not known. Without it the registry asks PushKit for nothing and no token
  ///   exists; nil leaves the registry as it is, which is that.
  public init(
    handler: RingPushHandler, allowed: Bool? = true, onToken: @escaping @Sendable (String?) -> Void
  ) {
    registry = PKPushRegistry(queue: .main)
    self.handler = handler
    self.onToken = onToken
    super.init()
    registry.delegate = self
    setAllowed(allowed)
  }

  /// Asks PushKit for VoIP pushes, or for none at a level that has no push (Maximum). Nil is a
  /// level that is not known yet and changes nothing. Call it on the main queue, the one of the
  /// registry's delegate.
  public func setAllowed(_ allowed: Bool?) {
    guard let allowed else { return }
    let types: Set<PKPushType> = allowed ? [.voIP] : []
    if registry.desiredPushTypes != types { registry.desiredPushTypes = types }
  }

  /// What PushKit is asked for now.
  var desiredPushTypes: Set<PKPushType>? { registry.desiredPushTypes }

  /// A registry that reports every push and ends it at once, for a process that has no call
  /// engine to hand a ring to.
  @MainActor
  public static func reportingOnly() -> VoipPushRegistry {
    VoipPushRegistry(
      handler: RingPushHandler(
        reporter: CallKitRingReporter(system: CallKitSystem(watchMayBePaired: { true })),
        verdict: { _ in .unreadable },
        onRing: { _, _, _, _, _ in false }),
      onToken: { _ in })
  }

  public func pushRegistry(
    _ registry: PKPushRegistry, didUpdate pushCredentials: PKPushCredentials, for type: PKPushType
  ) {
    guard type == .voIP else { return }
    onToken(pushCredentials.token.map { String(format: "%02x", $0) }.joined())
  }

  public func pushRegistry(_ registry: PKPushRegistry, didInvalidatePushTokenFor type: PKPushType) {
    if type == .voIP { onToken(nil) }
  }

  public func pushRegistry(
    _ registry: PKPushRegistry, didReceiveIncomingPushWith payload: PKPushPayload,
    for type: PKPushType, completion: @escaping () -> Void
  ) {
    guard type == .voIP else {
      completion()
      return
    }
    Diag.event(.pushWake, (.kind, Diag.providerAPNs), (.outcome, Diag.wakeRing))
    var fields: [String: String] = [:]
    for (key, value) in payload.dictionaryPayload {
      if let key = key as? String, let value = value as? String { fields[key] = value }
    }
    // APNs gives a VoIP push no send time and the payload carries none, so the age is unknown:
    // the ring deadline falls back to the 40 s of a ring without a network time.
    let finish = Completion(completion)
    handler.handle(payload: fields, ageMs: nil) { finish.call() }
  }
}

/// `RingReporter` over CallKit: the generic call is reported under `uuid` and ended by it.
public struct CallKitRingReporter: RingReporter {
  private let system: CallKitSystem

  public init(system: CallKitSystem) {
    self.system = system
  }

  public func reportNow(
    uuid: UUID, opensApp: Bool, completion: @escaping @Sendable (Bool) -> Void
  ) {
    system.reportIncomingNow(uuid: uuid, opensApp: opensApp, completion: completion)
  }

  public func end(uuid: UUID) async {
    await system.reportEnded(uuid: uuid, reason: .failed)
  }
}

/// PushKit's completion, which it calls from one place.
private final class Completion: @unchecked Sendable {
  private let body: () -> Void

  init(_ body: @escaping () -> Void) {
    self.body = body
  }

  func call() { body() }
}
