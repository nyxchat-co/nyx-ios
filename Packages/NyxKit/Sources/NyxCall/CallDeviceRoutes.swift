import Foundation
import NyxCallProtocol
import NyxDomain
import os

/// The devices behind the two ends of a call (navia's `docs/protocol.md`, 10.4, "Several
/// devices"). A call is a conversation's, so its peer is a root; the wire is between devices.
public protocol CallDevices: Sendable {
  /// The DID this device speaks as for our root `root`: its own device DID on a linked device,
  /// `root` on the main one.
  func ourDid(_ root: String) async -> String

  /// The DIDs that ring for the peer root `root`: `root` itself and its linked devices.
  func peerDids(_ root: String) async -> [String]
}

/// What the receiving side of the call lane asks before it hands a signal to the call: whether it
/// comes from the device the call runs with. Where the first answer wins, the signal of any other
/// device is dropped.
public protocol CallDeviceRouting: Sendable {
  /// True when `signal`, which arrived from the peer's device `device`, is for the call.
  func admit(_ signal: CallSignal, from device: String, peer: CallPeer) async -> Bool
}

/// Which devices of the peer a call goes to, per call id: all of them while it rings, and the one
/// that answered after (`CallDeviceRouting`). A call that arrived goes to the device that sent
/// its offer. Held in memory only, for the calls of this process.
final class CallRoutes: Sendable {
  enum Route: Sendable, Equatable {
    case outgoing(devices: [String], answered: String?)
    case incoming(device: String)
  }

  enum Answer: Sendable, Equatable {
    case first(others: [String])
    case again
    case late
  }

  enum Ending: Sendable, Equatable {
    case pass(others: [String])
    case drop
  }

  private struct State {
    var routes: [String: Route] = [:]
    var order: [String] = []
    /// The offer relays that asked for a dismiss, oldest first.
    var offers: [(relayID: String, callId: String, connection: Int)] = []
  }

  private static let capacity = 128
  private static let offerCapacity = 32

  private let state = OSAllocatedUnfairLock(initialState: State())

  func route(_ callId: String) -> Route? { state.withLock { $0.routes[callId] } }

  /// The offer of `callId` goes out as the relay `relayID` on the connection `connection`, asking
  /// for a dismiss.
  func offerRelayed(_ relayID: String, callId: String, connection: Int) {
    state.withLock { state in
      // Sent again, the relay counts on the connection it went out on last
      state.offers.removeAll { $0.relayID.utf8.elementsEqual(relayID.utf8) }
      state.offers.append((relayID, callId, connection))
      if state.offers.count > Self.offerCapacity { state.offers.removeFirst() }
    }
  }

  /// The call whose offer relay `relayID` was dismissed, once, and only on the connection it went
  /// out on.
  func dismissedOffer(_ relayID: String, connection: Int) -> String? {
    state.withLock { state in
      guard
        let index = state.offers.firstIndex(where: {
          $0.connection == connection && $0.relayID.utf8.elementsEqual(relayID.utf8)
        })
      else { return nil }
      return state.offers.remove(at: index).callId
    }
  }

  func setOutgoing(_ callId: String, devices: [String]) {
    set(callId, .outgoing(devices: devices, answered: nil))
  }

  func setIncoming(_ callId: String, device: String) {
    set(callId, .incoming(device: device))
  }

  /// The first answer of an outgoing call takes the call; the devices that still ring are `others`.
  func answered(_ callId: String, by device: String) -> Answer {
    state.withLock { state in
      guard case .outgoing(let devices, let answered)? = state.routes[callId] else { return .again }
      if let answered { return answered == device ? .again : .late }
      guard devices.contains(device) else { return .late }
      state.routes[callId] = .outgoing(devices: devices, answered: device)
      return .first(others: devices.filter { $0 != device })
    }
  }

  /// Whether an `end` of `reason` from `device` ends the call. While several devices ring, a
  /// decline or a busy from one ends the call on all (`others` are told); another end from one of
  /// them is only that device's.
  func ending(_ callId: String, from device: String, reason: EndReason) -> Ending {
    state.withLock { state in
      switch state.routes[callId] {
      case .outgoing(let devices, nil)?:
        guard devices.contains(device) else { return .drop }
        if devices.count == 1 { return .pass(others: []) }
        guard [.declined, .busy, .glare].contains(reason) else { return .drop }
        state.routes[callId] = .outgoing(devices: devices, answered: device)
        return .pass(others: devices.filter { $0 != device })
      case .outgoing(_, let answered?)?:
        return answered == device ? .pass(others: []) : .drop
      case .incoming(let expected)?:
        return expected == device ? .pass(others: []) : .drop
      case nil:
        return .pass(others: [])
      }
    }
  }

  /// Whether a signal that needs no decision (`ice`, `renegotiate`) is from the device the call
  /// runs with.
  func heard(_ callId: String, from device: String) -> Bool {
    state.withLock { state in
      switch state.routes[callId] {
      case .outgoing(let devices, nil)?: devices.contains(device)
      case .outgoing(_, let answered?)?: answered == device
      case .incoming(let expected)?: expected == device
      case nil: true
      }
    }
  }

  /// Whether `device` is a device of an outgoing call that did not take it, so an `end` to it
  /// may have to cancel a ring.
  func cancels(_ callId: String, device: String) -> Bool {
    state.withLock { state in
      guard case .outgoing(_, let answered)? = state.routes[callId] else { return false }
      return answered != device
    }
  }

  /// The DIDs a signal of `callId` goes to: the one device the call runs with, or `fallback`.
  func targets(_ callId: String, fallback: [String]) -> [String] {
    state.withLock { state in
      switch state.routes[callId] {
      case .outgoing(_, let answered?)?: [answered]
      case .outgoing(let devices, nil)?: devices
      case .incoming(let device)?: [device]
      case nil: fallback
      }
    }
  }

  private func set(_ callId: String, _ route: Route) {
    state.withLock { state in
      if state.routes.updateValue(route, forKey: callId) == nil {
        state.order.append(callId)
        if state.order.count > Self.capacity {
          state.routes[state.order.removeFirst()] = nil
        }
      }
    }
  }
}
