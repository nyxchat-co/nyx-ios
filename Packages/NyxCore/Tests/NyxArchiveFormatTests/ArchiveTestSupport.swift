import CryptoKit
import Foundation
import NyxFixtures
import NyxProtocol

@testable import NyxArchiveFormat

/// An `ArchiveOutput` that keeps what it is given.
final class MemoryOutput: ArchiveOutput {
  private(set) var bytes: [UInt8] = []
  private(set) var closeCount = 0

  func write(_ bytes: UnsafeRawBufferPointer) throws {
    self.bytes.append(contentsOf: bytes)
  }

  func close() throws {
    closeCount += 1
  }
}

/// An `ArchiveInput` over bytes, which gives out at most `chunk` bytes a call, so a reader is held
/// to short reads.
final class MemoryInput: ArchiveInput {
  private let bytes: [UInt8]
  private let chunk: Int
  private var offset = 0

  init(_ bytes: [UInt8], chunk: Int = Int.max) {
    self.bytes = bytes
    self.chunk = chunk
  }

  func read(into buffer: UnsafeMutableRawBufferPointer) throws -> Int {
    let count = min(buffer.count, bytes.count - offset, chunk)
    UnsafeMutableRawBufferPointer(rebasing: buffer[..<count])
      .copyBytes(from: bytes[offset..<(offset + count)])
    offset += count
    return count
  }
}

/// What a source throws, to tell its own failure from the archive's.
struct SourceFailure: Error, Equatable {}

/// An `ArchiveInput` that gives `bytes` and then throws `SourceFailure`.
final class FailingInput: ArchiveInput {
  private let inner: MemoryInput

  init(_ bytes: [UInt8]) {
    inner = MemoryInput(bytes)
  }

  func read(into buffer: UnsafeMutableRawBufferPointer) throws -> Int {
    let read = try inner.read(into: buffer)
    if read == 0 && !buffer.isEmpty { throw SourceFailure() }
    return read
  }
}

/// A source of `count` bytes the pattern `(i * 31 + 7) & 0xFF` makes, without holding them.
final class PatternInput: ArchiveInput {
  private let count: Int
  private var offset = 0

  init(count: Int) {
    self.count = count
  }

  func read(into buffer: UnsafeMutableRawBufferPointer) throws -> Int {
    let n = min(buffer.count, count - offset)
    for index in 0..<n { buffer[index] = UInt8(truncatingIfNeeded: (offset + index) &* 31 &+ 7) }
    offset += n
    return n
  }
}

/// A sink that keeps only a digest and a length, for streams too large to hold.
final class DigestOutput: ArchiveOutput {
  private var hash = SHA256()
  private(set) var count = 0

  var hex: String {
    var copy = hash
    return Hex.string(Array(copy.finalize()))
  }

  func write(_ bytes: UnsafeRawBufferPointer) throws {
    hash.update(bufferPointer: bytes)
    count += bytes.count
  }

  func close() throws {}
}

enum Hex {
  static func string(_ bytes: some Sequence<UInt8>) -> String {
    bytes.map { String(format: "%02x", $0) }.joined()
  }

  static func bytes(_ text: String) -> [UInt8] {
    var result: [UInt8] = []
    var high: UInt8?
    for scalar in text.utf8 {
      let digit: UInt8
      switch scalar {
      case UInt8(ascii: "0")...UInt8(ascii: "9"): digit = scalar - UInt8(ascii: "0")
      case UInt8(ascii: "a")...UInt8(ascii: "f"): digit = scalar - UInt8(ascii: "a") + 10
      default: preconditionFailure("Not hex")
      }
      if let first = high {
        result.append(first << 4 | digit)
        high = nil
      } else {
        high = digit
      }
    }
    precondition(high == nil, "Odd hex length")
    return result
  }
}

func sha256Hex(_ bytes: [UInt8]) -> String {
  Hex.string(Array(SHA256.hash(data: bytes)))
}

/// Reads all of `input`.
func readAll(_ input: some ArchiveInput) throws -> [UInt8] {
  var result: [UInt8] = []
  var buffer = [UInt8](repeating: 0, count: 8192)
  while true {
    let read = try buffer.withUnsafeMutableBytes { try input.read(into: $0) }
    if read == 0 { return result }
    result += buffer[..<read]
  }
}

/// `(i * 31 + 7) & 0xFF`, the plaintext of the fixture's streams and media.
func pattern(_ count: Int) -> [UInt8] {
  (0..<count).map { UInt8(truncatingIfNeeded: $0 &* 31 &+ 7) }
}

/// The fixture `backup_archive_fixture.json`, which `scripts/fixtures/backup/generate.sh` writes
/// from nyx-android's own classes. It is read with the org.json port, as the Kotlin side reads it.
struct BackupArchiveFixture {
  static let shared = Result { try BackupArchiveFixture() }

  let root: JSONObject

  init() throws {
    root = try JSONObject(
      parsing: String(decoding: Fixtures.data("backup_archive_fixture.json"), as: UTF8.self))
  }

  func array(_ name: String) throws -> [JSONObject] {
    guard let array = root.optJSONArray(name) else { throw FixtureError.missing(name) }
    return try (0..<array.count).map { index in
      guard let object = array.optJSONObject(index) else { throw FixtureError.missing(name) }
      return object
    }
  }

  func object(_ name: String) throws -> JSONObject {
    guard let object = root.optJSONObject(name) else { throw FixtureError.missing(name) }
    return object
  }
}

enum FixtureError: Error { case missing(String) }

extension JSONObject {
  func str(_ name: String) throws -> String {
    guard let value = opt(name)?.stringValue else { throw FixtureError.missing(name) }
    return value
  }

  func int(_ name: String) throws -> Int {
    guard let value = opt(name)?.integerValue else { throw FixtureError.missing(name) }
    return Int(value)
  }

  func bool(_ name: String) throws -> Bool {
    guard case .bool(let value) = opt(name) else { throw FixtureError.missing(name) }
    return value
  }

  func hexBytes(_ name: String) throws -> [UInt8] { Hex.bytes(try str(name)) }

  func list(_ name: String) throws -> [JSONObject] {
    guard let array = optJSONArray(name) else { throw FixtureError.missing(name) }
    return try (0..<array.count).map { index in
      guard let object = array.optJSONObject(index) else { throw FixtureError.missing(name) }
      return object
    }
  }
}

/// A record the fixture lists, in the form its generator describes a body in.
struct FixtureItem {
  enum Kind: Equatable {
    case data(type: Int, payload: [UInt8])
    case media(name: String, size: Int, content: [UInt8])
  }

  let kind: Kind

  init(_ object: JSONObject) throws {
    switch try object.str("kind") {
    case "data":
      kind = .data(type: try object.int("type"), payload: try object.hexBytes("payload"))
    case "media":
      kind = .media(
        name: try object.str("name"), size: try object.int("size"),
        content: try object.hexBytes("content"))
    default:
      throw FixtureError.missing("kind")
    }
  }

  func write(to writer: ArchiveWriter) throws {
    switch kind {
    case .data(let type, let payload):
      try writer.writeRecord(type: type, payload: payload)
    case .media(let name, let size, let content):
      try writer.writeMedia(name: name, size: Int64(size), content: MemoryInput(content))
    }
  }
}
