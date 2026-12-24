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
  private let preferences: any AutoDownloadPreferences
  private let countWait: Duration
  /// The plan was just bought for the first time, and the issuer took no set since.
  private let justBought = OSAllocatedUnfairLock(initialState: false)

  init(
    store: PayStore, transport: PayIssueTransport,
    familyCredential: @escaping @Sendable () async -> PayCredential?,
    preferences: any AutoDownloadPreferences,
    countWait: Duration = .seconds(20),
    newCode: @escaping @Sendable () -> String = FamilySlots.randomCode
  ) {
    self.store = store
    self.transport = transport
    self.familyCredential = familyCredential
    self.preferences = preferences
    self.countWait = countWait
    self.newCode = newCode
  }

  public func list() async -> [String] {
    (try? await lock.withLock { try await store.slotCodes() }) ?? []
  }

  public func knowsAll() async -> Bool {
    guard let held = try? await store.slotCodes() else { return false }
    return await knowsAll(held)
  }

  // The mark is for an issuer that does not answer: a phone the payer no longer uses still finds
  // its own there
  private func knowsAll(_ held: [String]) async -> Bool {
    if let others = await others(than: held) { return others == 0 }
    guard let mark = try? preferences.getString(Self.acceptedKey) else {
      return held.isEmpty && justBought.withLock { $0 }
    }
    return mark == Self.mark(held)
  }

  /// How many codes the issuer holds that are not in `held`, or nil when it does not say in
  /// `countWait`.
  private func others(than held: [String]) async -> Int? {
    await withTaskGroup(of: Int?.self) { [transport, familyCredential, countWait] group in
      group.addTask {
        guard let credential = await familyCredential(),
          let body = try? Self.body(credential: credential, codes: held)
        else { return nil }
        return try? await transport.otherFamilySlots(body)
      }
      group.addTask {
        try? await Task.sleep(for: countWait)
        return nil
      }
      defer { group.cancelAll() }
      return await group.next() ?? nil
    }
  }

  public func add(confirmed: Bool) async -> SlotsResult {
    await change { held in
      guard held.count < FamilyPlan.maxCodes else { return .refuse(.full) }
      if !confirmed, await !self.knowsAll(held) { return .refuse(.unconfirmed) }
      let code = self.newCode()
      return .send(held + [code], { try await self.store.addCode(code, kind: Self.kind) })
    }
  }

  /// The family plan was bought on this phone by an account that never had a plan, so no code of
  /// it exists yet.
  func boughtFirst() {
    justBought.withLock { $0 = true }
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

  /// Where the mark of the last set the issuer took from this phone is kept. It stays on the
  /// phone: a backup and a transfer to another phone carry the codes without it.
  private static let acceptedKey = "pay_slots_accepted"

  /// Names a set of codes without naming a code.
  private static func mark(_ codes: [String]) -> String {
    hashHex(codes.map(hashHex).sorted().joined(separator: ","))
  }

  private enum Change {
    case send(_ set: [String], _ keep: () async throws -> Void)
    case refuse(SlotsResult)
  }

  private func change(_ next: @escaping @Sendable ([String]) async -> Change) async -> SlotsResult {
    // A task of its own, so leaving the screen does not cancel a change the issuer may have taken
    await Task {
      do {
        return try await lock.withLock {
          let held = try await store.slotCodes()
          let set: [String]
          let keep: () async throws -> Void
          switch await next(held) {
          case .refuse(let result): return result
          case .send(let codes, let then): (set, keep) = (codes, then)
          }
          guard let credential = await familyCredential() else { return .noFamilyPurchase }
          let body = try Self.body(credential: credential, codes: set)
          switch try await transport.familySlots(body) {
          case .ok:
            justBought.withLock { $0 = false }
            try await keep()
            try? preferences.putString(Self.acceptedKey, Self.mark(set))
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
