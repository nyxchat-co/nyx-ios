import Foundation
import NyxNetwork
import NyxProtocol
import os

// The control-plane fakes that NyxNetworkTests and NyxAttachmentsTests share: the blob control
// tests run the real `MediatorControlClient` over the same fakes as its own tests, as nyx-android's
// `BlobControlTest` mocks the same Navia pack and socket write as `MediatorControlClientTest`.

/// A `MediatorFramePacking` that records every pack and answers as the test scripts it: by default
/// `PACKED`, as Android's tests stub `packDirectIfOpen`.
public final class FakeFramePacker: MediatorFramePacking {
  public static let packed = "packed-control-frame"

  public struct Call: Sendable, Equatable {
    public let plaintext: String
    public let from: String
    public let to: String
    public let openNavia: Bool

    public init(plaintext: String, from: String, to: String, openNavia: Bool) {
      self.plaintext = plaintext
      self.from = from
      self.to = to
      self.openNavia = openNavia
    }
  }

  public typealias Behaviour = @Sendable (Call) async throws -> MediatorPack

  private let state = OSAllocatedUnfairLock(
    initialState: (calls: [Call](), behaviour: Behaviour?.none))

  public init() {}

  /// The packs so far, oldest first.
  public var calls: [Call] { state.withLock { $0.calls } }

  /// The plaintexts packed so far, parsed.
  public var plaintexts: [JSONObject] {
    calls.compactMap { try? JSONObject(parsing: $0.plaintext) }
  }

  /// The id of the last plaintext packed.
  public var lastID: String { plaintexts.last?.optString("id") ?? "" }

  /// What every pack does from now on; nil packs to `packed`.
  public func answer(_ behaviour: Behaviour?) {
    state.withLock { $0.behaviour = behaviour }
  }

  public func packDirect(_ plaintext: String, from: String, to: String, openNavia: Bool)
    async throws -> MediatorPack
  {
    let call = Call(plaintext: plaintext, from: from, to: to, openNavia: openNavia)
    let behaviour = state.withLock { state in
      state.calls.append(call)
      return state.behaviour
    }
    guard let behaviour else { return .packed(Self.packed) }
    return try await behaviour(call)
  }
}

/// A `MediatorConnectionWriter` that records every write and answers as the test scripts it: by
/// default it takes the frame.
public final class FakeConnectionWriter: MediatorConnectionWriter {
  public struct Write: Sendable, Equatable {
    public let connectionID: Int
    public let frame: String

    public init(connectionID: Int, frame: String) {
      self.connectionID = connectionID
      self.frame = frame
    }
  }

  public typealias Behaviour = @Sendable (Write) async throws -> Bool

  private let state = OSAllocatedUnfairLock(
    initialState: (writes: [Write](), probes: [Int](), behaviour: Behaviour?.none))

  public init() {}

  /// The writes so far, oldest first.
  public var writes: [Write] { state.withLock { $0.writes } }

  /// The connections the client asked to have probed, oldest first.
  public var probes: [Int] { state.withLock { $0.probes } }

  /// What every write does from now on; nil takes the frame.
  public func answer(_ behaviour: Behaviour?) {
    state.withLock { $0.behaviour = behaviour }
  }

  public func sendOnConnection(_ connectionID: Int, frame: String) async throws -> Bool {
    let write = Write(connectionID: connectionID, frame: frame)
    let behaviour = state.withLock { state in
      state.writes.append(write)
      return state.behaviour
    }
    guard let behaviour else { return true }
    return try await behaviour(write)
  }

  public func probeAfterControlTimeout(_ connectionID: Int) {
    state.withLock { $0.probes.append(connectionID) }
  }
}
