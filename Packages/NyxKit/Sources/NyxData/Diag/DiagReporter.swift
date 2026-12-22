import Foundation
import NyxDomain
import NyxFoundation
import os

/// Carries a sealed report to the mediator: the PUT of `/diag/v1/reports/{id}`, with its proof of
/// work, over Tor and nothing else. It returns the HTTP status.
public protocol DiagTransport: Sendable {
  func put(id: String, ciphertext: Data) async throws -> Int
}

/// The mediator did not store the report.
public enum DiagUploadError: Error, Sendable, Equatable {
  /// No report is sealed.
  case nothingSealed
  /// The mediator answered `status` and kept nothing: 428 for a proof it did not take, 503 at a
  /// cap, 400 or 413 for a body it does not take.
  case refused(status: Int)
}

/// The report of the diagnostic log: sealed on the button, held in a file until the mediator has
/// it, sent on the button. Nothing here runs by itself.
///
/// The sealed report is the age file of navia, a constant 131,386 bytes, written beside its 10
/// character id to `diag/pending` under Application Support. The log is empty from the moment of
/// the seal, so a report that does not arrive is sent again from the file, never sealed twice.
/// The file holds nothing of the phone that the header and the lines did not say, and only the
/// support keys open it.
public final class DiagReporter: DiagnosticsRepository {
  /// Navia's platform ordinal for iOS (`diag-render`'s table).
  static let platform: UInt8 = 1
  static let idLength = 10

  private let log: DiagLog
  private let transport: any DiagTransport
  private let pending: URL
  private let header: @Sendable () -> (build: UInt32, os: UInt16, level: UInt8)
  private let wait: @Sendable () -> Duration
  private let sleep: @Sendable (Duration) async throws -> Void
  private let sealing = AsyncLock()

  /// - Parameters:
  ///   - header: the app's build number, the OS major version and the privacy level (0 to 2).
  ///   - wait: how long to wait before the request, so its arrival says nothing of the press.
  public init(
    log: DiagLog, transport: any DiagTransport, directory: URL,
    header: @escaping @Sendable () -> (build: UInt32, os: UInt16, level: UInt8),
    wait: @escaping @Sendable () -> Duration = { .seconds(Int.random(in: 0...120)) },
    sleep: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) }
  ) {
    self.log = log
    self.transport = transport
    pending = directory.appending(path: "diag/pending", directoryHint: .notDirectory)
    self.header = header
    self.wait = wait
    self.sleep = sleep
  }

  public func lines() async -> [String] {
    await log.lines()
  }

  public func pendingCode() -> String? {
    held().map { Self.displayed($0.id) }
  }

  public func seal() async throws -> String {
    try await sealing.withLock {
      if let report = held() { return Self.displayed(report.id) }
      let fields = header()
      let sealed = try await log.seal(
        platform: Self.platform, build: fields.build, os: fields.os, level: fields.level)
      try FileManager.default.createDirectory(
        at: pending.deletingLastPathComponent(), withIntermediateDirectories: true)
      try (Data(sealed.id.utf8) + sealed.ciphertext).write(
        to: pending, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
      try pending.excludeFromBackup()
      return sealed.displayId
    }
  }

  public func send() async throws {
    guard let report = held() else { throw DiagUploadError.nothingSealed }
    try await sleep(wait())
    let status = try await transport.put(id: report.id, ciphertext: report.ciphertext)
    // 409: the mediator has this id already, which an earlier try that lost its answer stored
    guard status == 201 || status == 409 else { throw DiagUploadError.refused(status: status) }
    try? FileManager.default.removeItem(at: pending)
  }

  public func clear() async {
    try? FileManager.default.removeItem(at: pending)
    await log.clear()
  }

  private func held() -> (id: String, ciphertext: Data)? {
    guard let data = try? Data(contentsOf: pending), data.count > Self.idLength else { return nil }
    let id = String(decoding: data.prefix(Self.idLength), as: UTF8.self)
    return (id, data.dropFirst(Self.idLength))
  }

  private static func displayed(_ id: String) -> String {
    "\(id.prefix(5))-\(id.dropFirst(5))"
  }
}
