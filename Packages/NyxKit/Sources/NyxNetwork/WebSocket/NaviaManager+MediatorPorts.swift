import Foundation
import NyxDomain
import NyxNavia

/// The app's Navia behind the socket's ports: the calls nyx-android's `WebSocketManager` and
/// `MediatorControlClient` make on its `NaviaManager`.
///
/// NyxNavia cannot see this module's ports, so the conformance lives here, beside them. Navia's
/// error types stay in NyxNavia: a closed Navia comes back as an answer, and an unpack failure as
/// its kind and name (`NaviaManager.unpackFailureKind(of:)`, `NaviaManager.failureName(of:)`).
extension NaviaManager: MediatorFramePacking {
  /// `packDirect` with `openNavia`, which opens a closed Navia; `packDirectIfOpen` without it.
  ///
  /// - Returns: `.naviaClosed` when Navia is closed (`NaviaClosedError`) or the key gate refuses
  ///   to open it (`KeyGateClosedError`).
  public func packDirect(_ plaintext: String, from: String, to: String, openNavia: Bool)
    async throws
    -> MediatorPack
  {
    do {
      let packed =
        openNavia
        ? try await packDirect(plaintext, from: from, to: to)
        : try await packDirectIfOpen(plaintext, from: from, to: to)
      return .packed(packed)
    } catch is NaviaClosedError {
      return .naviaClosed
    } catch is KeyGateClosedError {
      return .naviaClosed
    }
  }
}

extension NaviaManager: MailboxPeerPacking {
  public func packMailboxPeerDirect(_ plaintext: String, from: String, to: String) async throws
    -> MediatorPack
  {
    do {
      return .packed(try await packMailboxPeerDirectIfOpen(plaintext, from: from, to: to))
    } catch is NaviaClosedError {
      return .naviaClosed
    } catch is KeyGateClosedError {
      return .naviaClosed
    }
  }
}

extension NaviaManager: CallRingAuthority {
  public func ringToken(ownDid: String, peerDid: String) async throws -> Data? {
    do {
      return try await callTokenIfOpen(ownDid: ownDid, peerDid: peerDid)
    } catch is NaviaClosedError {
      return nil
    } catch is KeyGateClosedError {
      return nil
    }
  }

  public func ringVerifier(ownDid: String, peerDid: String) async throws -> Data? {
    do {
      return try await callVerifierIfOpen(ownDid: ownDid, peerDid: peerDid)
    } catch is NaviaClosedError {
      return nil
    } catch is KeyGateClosedError {
      return nil
    }
  }
}

extension NaviaManager: MediatorSocketNavia {
  /// `unpackMessageIfOpen`, with a closed Navia as `.naviaClosed` and every other failure but a
  /// cancellation as `.failed`.
  public func unpackIfOpen(_ packedMessage: String) async throws -> MediatorUnpack {
    do {
      return .unpacked(try await unpackMessageIfOpen(packedMessage))
    } catch is NaviaClosedError {
      return .naviaClosed
    } catch is CancellationError {
      throw CancellationError()
    } catch {
      return .failed(
        MediatorUnpackFailure(
          kind: Self.kind(of: error), name: NaviaManager.failureName(of: error),
          diagErr: Diag.naviaErr(error)))
    }
  }

  /// `isWhistleDidIfOpen(_:)` or `isMailboxDidIfOpen(_:)`, with a closed Navia as `.naviaClosed`: a
  /// delivery to either kind of account belongs to that account's own link, never to the main
  /// socket.
  public func whistleVerdictIfOpen(_ did: String) async throws -> WhistleDidVerdict {
    do {
      var ownLink = try await isWhistleDidIfOpen(did)
      if !ownLink { ownLink = try await isMailboxDidIfOpen(did) }
      return ownLink ? .whistle : .notWhistle
    } catch is NaviaClosedError {
      return .naviaClosed
    }
  }

  private static func kind(of error: any Error) -> MediatorUnpackFailure.Kind {
    switch NaviaManager.unpackFailureKind(of: error) {
    case .frameFault: .frameFault
    case .timeVerdict: .timeVerdict
    case .other: .other
    }
  }
}
