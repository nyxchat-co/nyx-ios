import Foundation
import NyxDomain
import NyxFoundation
import NyxProtocol

/// `AccountCloseChannel` on the main socket: the `account-close` page as a control frame
/// (`MediatorControlClient.request`), with no feature check: the app relies on the mediator
/// handling `account-close`. A mediator that does not know the type ACKs it like any unknown one,
/// so there is no capability to read first. The port of nyx-android's `AccountCloseChannelImpl`.
public struct MediatorAccountClose: AccountCloseChannel {
  public static let typeAccountClose = "https://didcomm.org/navia/1.0/account-close"
  static let pageTimeout = Duration.seconds(30)
  static let connectWait = Duration.seconds(30)

  private let controlClient: MediatorControlClient
  private let socket: any WebSocketRepository
  private let expect: @Sendable (Bool) -> Void
  private let stopAdvertisingNow: @Sendable (Bool) -> Void
  private let clock: any Clock<Duration>

  /// `expect` is `WebSocketManager.expectClose(_:)`, `stopAdvertising` is
  /// `MediatorAuthAdvertiser.setStopped(_:)`.
  public init(
    controlClient: MediatorControlClient, socket: any WebSocketRepository,
    expect: @escaping @Sendable (Bool) -> Void,
    stopAdvertising: @escaping @Sendable (Bool) -> Void,
    clock: any Clock<Duration> = ContinuousClock()
  ) {
    self.stopAdvertisingNow = stopAdvertising
    self.controlClient = controlClient
    self.socket = socket
    self.expect = expect
    self.clock = clock
  }

  public func connect() async -> Bool {
    do {
      try await socket.connect()
      guard try await socket.awaitConnected(timeoutMs: Int64(Self.connectWait.wholeMilliseconds))
      else { return false }
      let control = controlClient
      let session = try await withTimeoutOrNil(Self.connectWait, clock: clock) {
        for await connection in control.observeConnection() where connection?.session != nil {
          return true
        }
        return false
      }
      return session == true
    } catch {
      return false
    }
  }

  public func sendPage(_ dids: [String], last: Bool) async -> Bool {
    var array = JSONArray()
    for did in dids { array.put(did) }
    var members = JSONObject()
    members.put("dids", array)
    members.put("last", last)
    let result = try? await controlClient.request(
      Self.typeAccountClose, requires: [], members: members, timeout: Self.pageTimeout)
    return result == .acked
  }

  public func expectClose(_ expected: Bool) {
    expect(expected)
  }

  public func stopAdvertising(_ stopped: Bool) {
    stopAdvertisingNow(stopped)
  }
}
