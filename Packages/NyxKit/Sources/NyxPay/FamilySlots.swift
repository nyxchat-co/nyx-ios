import CryptoKit
import Foundation
import NyxDomain
import NyxFoundation
import NyxPersistence
import os

/// The codes the payer of a family plan makes: up to `FamilyPlan.maxCodes`, each handed to one
/// person, who redeems it as a family code. The issuer holds only their hashes, and the set is
/// replaced whole at every change, so a code is kept on this device only once the issuer has
/// taken the set it is in.
public final class FamilySlots: FamilyCodesService {
  private let store: PayStore
  private let transport: PayIssueTransport
  private let familyCredential: @Sendable () async -> PayCredential?
  private let newCode: @Sendable () -> String
  private let lock = AsyncLock()
  /// The issuer is known to hold no code: the last set it took from here in this run was empty, or
  /// the plan was just bought for the first time.
  private let issuerHoldsNone = OSAllocatedUnfairLock(initialState: false)

  init(
    store: PayStore, transport: PayIssueTransport,
    familyCredential: @escaping @Sendable () async -> PayCredential?,
    newCode: @escaping @Sendable () -> String = FamilySlots.randomCode
  ) {
    self.store = store
    self.transport = transport
    self.familyCredential = familyCredential
    self.newCode = newCode
  }

  public func list() async -> [String] {
    (try? await lock.withLock { try await store.slotCodes() }) ?? []
  }

  public func add(confirmed: Bool) async -> SlotsResult {
    await change { held in
      guard held.count < FamilyPlan.maxCodes else { return .refuse(.full) }
      guard !held.isEmpty || confirmed || self.issuerHoldsNone.withLock({ $0 }) else {
        return .refuse(.unconfirmed)
      }
      let code = self.newCode()
      return .send(held + [code], { try await self.store.addCode(code, kind: Self.kind) })
    }
  }

  /// The family plan was bought on this phone by an account that never had a plan, so no code of
  /// it exists yet.
  func boughtFirst() {
    issuerHoldsNone.withLock { $0 = true }
  }

  public func remove(_ code: String) async -> SlotsResult {
    await change { held in
      .send(held.filter { $0 != code }, { try await self.store.dropCode(code, kind: Self.kind) })
    }
  }

  public func reset() async -> SlotsResult {
    await change { _ in .send([], { try await self.store.dropCodes(kind: Self.kind) }) }
  }

  private static let kind = "slot"

  private enum Change {
    case send(_ set: [String], _ keep: () async throws -> Void)
    case refuse(SlotsResult)
  }

  private func change(_ next: @escaping @Sendable ([String]) -> Change) async -> SlotsResult {
    // A task of its own, so leaving the screen does not cancel a change the issuer may have taken
    await Task {
      do {
        return try await lock.withLock {
          let held = try await store.slotCodes()
          let set: [String]
          let keep: () async throws -> Void
          switch next(held) {
          case .refuse(let result): return result
          case .send(let codes, let then): (set, keep) = (codes, then)
          }
          guard let credential = await familyCredential() else { return .noFamilyPurchase }
          let body = try Self.body(credential: credential, codes: set)
          switch try await transport.familySlots(body) {
          case .ok:
            issuerHoldsNone.withLock { $0 = set.isEmpty }
            try await keep()
            return .done(try await store.slotCodes())
          case .notEntitled: return .noFamilyPurchase
          case .rejected: return .rejected
          case .unreachable: return .failed
          }
        }
      } catch {
        return .failed
      }
    }.value
  }

  /// The lowercase hex of the SHA-256 of the code's UTF-8 bytes, as the issuer keeps it.
  static func hashHex(_ code: String) -> String {
    SHA256.hash(data: Data(code.utf8)).map { String(format: "%02x", $0) }.joined()
  }

  /// Sixteen random bytes as base64url without padding, 22 characters.
  @Sendable static func randomCode() -> String {
    Base64Url.encode(Data((0..<16).map { _ in UInt8.random(in: .min ... .max) }))
  }

  private struct Body: Encodable {
    struct Credential: Encodable {
      let kind: String
      let value: String
    }
    let credential: Credential
    let slots: [String]
  }

  static func body(credential: PayCredential, codes: [String]) throws -> Data {
    let encoder = JSONEncoder()
    encoder.outputFormatting = .sortedKeys
    return try encoder.encode(
      Body(
        credential: .init(kind: credential.kind, value: credential.value),
        slots: codes.map(hashHex)))
  }
}
