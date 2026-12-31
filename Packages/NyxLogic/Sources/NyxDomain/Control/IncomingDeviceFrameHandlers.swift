import NyxFoundation
import NyxProtocol

/// What applying the device frames of a peer needs of the data layer.
public protocol DeviceFramesRepository: Sendable {
  /// Applies the `devices` frame `messageJson` carries: the peer root's signed list, and the spare
  /// bundles for the devices it adds. A frame that fails a check is dropped with a log line that
  /// names no DID.
  ///
  /// - Throws: `CancellationError`, and a failure that a later run can succeed at.
  func applyDevices(messageJson: String) async throws

  /// Keeps the spare bundle a `spare` frame carries, for the device that sent it.
  ///
  /// - Throws: As `applyDevices(messageJson:)`.
  func applySpare(messageJson: String) async throws
}

/// Hands the `navia/1.0/devices` frames to `DeviceFramesRepository` and lets every other type go
/// by.
public final class IncomingDevicesHandler: Sendable {
  private let repository: any DeviceFramesRepository

  public init(repository: any DeviceFramesRepository) {
    self.repository = repository
  }

  public func handleMessage(_ message: String) async throws {
    guard let json = try? JSONObject(parsing: message),
      json.optString("type", fallback: "").isSameText(as: DIDCommType.devices.rawValue)
    else { return }
    try await repository.applyDevices(messageJson: message)
  }
}

/// Hands the `navia/1.0/spare` frames to `DeviceFramesRepository` and lets every other type go by.
public final class IncomingSpareHandler: Sendable {
  private let repository: any DeviceFramesRepository

  public init(repository: any DeviceFramesRepository) {
    self.repository = repository
  }

  public func handleMessage(_ message: String) async throws {
    guard let json = try? JSONObject(parsing: message),
      json.optString("type", fallback: "").isSameText(as: DIDCommType.spare.rawValue)
    else { return }
    try await repository.applySpare(messageJson: message)
  }
}

/// What applying a `sync` frame of one of our own devices needs of the data layer.
public protocol SyncFramesRepository: Sendable {
  /// Applies the items of the `sync` frame `messageJson` carries, under the rules of who may send
  /// what, and runs the checks of a peer message that names a stale device list. A frame from a
  /// DID that is not a device of ours changes nothing.
  ///
  /// - Throws: `CancellationError`, and a failure that a later run can succeed at.
  func applySync(messageJson: String) async throws

  /// Looks at the peer message `messageJson` for a stale device list (`dl`), and relays it to the
  /// devices of ours the sender missed. Only the main device does. `newCall` says that the message
  /// started a group call not known here, which is when the sender's list may not wait.
  func checkStaleList(messageJson: String, newCall: Bool) async throws
}

/// Hands the `navia/1.0/sync` frames to `SyncFramesRepository`, the `link`, `link-accept` and `link-refused` frames
/// that open a link pair to `LinkFrameHandler`, and shows every peer message to its stale-list
/// check.
public final class IncomingSyncHandler: Sendable {
  private let repository: any SyncFramesRepository
  private let links: (any LinkFrameHandler)?

  private let heard: @Sendable () async -> Void

  /// - Parameter heard: told once a frame of a link pair is taken.
  public init(
    repository: any SyncFramesRepository, links: (any LinkFrameHandler)? = nil,
    heard: @escaping @Sendable () async -> Void = {}
  ) {
    self.repository = repository
    self.links = links
    self.heard = heard
  }

  public func handleMessage(_ message: String) async throws {
    guard let json = try? JSONObject(parsing: message) else { return }
    let type = json.optString("type", fallback: "")
    if type.isSameText(as: DIDCommType.sync.rawValue) {
      try await repository.applySync(messageJson: message)
      await heard()
    } else if type.isSameText(as: DIDCommType.link.rawValue)
      || type.isSameText(as: DIDCommType.linkAccept.rawValue)
      || type.isSameText(as: DIDCommType.linkRefused.rawValue)
    {
      // The first frames of a link pair arrive on the pair the items do
      guard let from = json.optNonEmptyString("from"),
        let to = json.optJSONArray("to")?.optNonEmptyString(0)
      else { return }
      try await links?.take(type: type, from: from, to: to, body: json.opt("body"))
      await heard()
    } else if !type.isSameText(as: DIDCommType.gcallStart.rawValue) {
      // A call start waits for `callStart`, which knows whether its call is new
      try await repository.checkStaleList(messageJson: message, newCall: false)
    }
  }

  /// The stale-list check of a `gcall-start` that was applied; `newCall` when it recorded a call.
  public func callStart(_ message: String, newCall: Bool) async throws {
    try await repository.checkStaleList(messageJson: message, newCall: newCall)
  }
}
