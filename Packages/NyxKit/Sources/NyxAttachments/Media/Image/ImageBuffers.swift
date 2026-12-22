import Foundation
import NyxBlobCrypto
import NyxFoundation

/// Bytes of a picture held in memory this type owns, which grows as bytes are added and is zeroed
/// through `memset_s` whenever it lets go of them: when it outgrows its storage (the old storage),
/// on `zero()`, on `detach()` and when it is released. What nyx-android does with a `ByteArray` it
/// grows by `copyOf` and then `fill(0)`s.
///
/// Its storage comes from `malloc`, so a failed allocation is a nil the caller refuses with, where
/// Android catches `OutOfMemoryError`; the system may still end the process first.
///
/// Not `Sendable`: one caller fills and reads it.
final class ZeroingBuffer {
  private var storage: UnsafeMutableRawPointer?
  private(set) var capacity: Int
  /// How many bytes it holds.
  private(set) var count = 0

  /// An empty buffer with room for `capacity` bytes (at least one); nil when that cannot be
  /// allocated.
  init?(capacity: Int) {
    let capacity = max(capacity, 1)
    guard let storage = malloc(capacity) else { return nil }
    self.storage = storage
    self.capacity = capacity
  }

  deinit {
    release()
  }

  /// Room left before it must grow.
  var free: Int { capacity - count }

  /// Grows the storage to `capacity` bytes, copying what it holds and zeroing the old storage;
  /// false when that cannot be allocated, which leaves it as it was.
  func grow(to capacity: Int) -> Bool {
    guard capacity > self.capacity else { return true }
    guard let grown = malloc(capacity) else { return false }
    if let storage {
      grown.copyMemory(from: storage, byteCount: count)
      zeroBytes(UnsafeMutableRawBufferPointer(start: storage, count: self.capacity))
      Foundation.free(storage)
    }
    storage = grown
    self.capacity = capacity
    return true
  }

  /// Appends `bytes`, which must fit in `free`.
  func append(_ bytes: UnsafeRawBufferPointer) {
    precondition(bytes.count <= free, "ZeroingBuffer.append past its capacity")
    guard let storage, let base = bytes.baseAddress, bytes.count > 0 else { return }
    (storage + count).copyMemory(from: base, byteCount: bytes.count)
    count += bytes.count
  }

  /// Reads at most `limit` bytes of `source` into the free room and returns how many, 0 at its
  /// end.
  func read(from source: any BlobByteSource, limit: Int) throws -> Int {
    let room = min(limit, free)
    guard let storage, room > 0 else { return 0 }
    let read = try source.read(
      into: UnsafeMutableRawBufferPointer(start: storage + count, count: room))
    count += read
    return read
  }

  /// Runs `body` on what it holds.
  func withUnsafeBytes<Result>(_ body: (UnsafeRawBufferPointer) throws -> Result) rethrows
    -> Result
  {
    try body(UnsafeRawBufferPointer(start: storage, count: count))
  }

  /// What it holds as a `Data` that refers to this buffer's storage instead of a copy of it, and
  /// keeps the buffer alive for as long as the `Data`, or any `CFData` bridged from it, lives. A
  /// `zero()` reaches its bytes. Foundation keeps a `Data` of up to 14 bytes inline, in the value
  /// itself, so bytes that few are copied into it, out of reach of `zero()`; no picture is that
  /// short.
  func sharedData() -> Data {
    guard let storage, count > 0 else { return Data() }
    return Data(
      bytesNoCopy: storage, count: count,
      deallocator: .custom { [self] _, _ in withExtendedLifetime(self) {} })
  }

  /// Zeroes what it holds; it is empty from then on.
  func zero() {
    if let storage { zeroBytes(UnsafeMutableRawBufferPointer(start: storage, count: capacity)) }
    count = 0
  }

  /// What it holds, as a `SecretBytes` of exactly that size, which owns it from then on; this
  /// buffer is zeroed and left empty.
  func detach() -> SecretBytes {
    let detached = withUnsafeBytes { SecretBytes(copying: $0) }
    zero()
    return detached
  }

  private func release() {
    guard let storage else { return }
    zeroBytes(UnsafeMutableRawBufferPointer(start: storage, count: capacity))
    Foundation.free(storage)
    self.storage = nil
  }
}

/// Keeps what an encoder writes in memory, and refuses the byte past `limit`: nyx-android's
/// `CappedBuffer`. A re-encoded photo is encrypted straight from memory and never rests on disk as
/// plaintext (`docs/protocols/attachments.md`, "On the device").
///
/// Each storage it outgrows is zeroed once its bytes are copied on (`ZeroingBuffer`), so the only
/// copy is the one `detach()` hands over, or `zero()` clears. The platform encoder stops at a write
/// it refuses and reports a failure (`BitmapEncoder`), so `exceeded` says afterwards whether the
/// limit is why it stopped. A write that cannot get the memory to grow fails too, as
/// `EncoderOutputError.overLimit`, with `exceeded` false and `outOfMemory` true.
final class CappedImageOutput: BlobByteSink {
  private let limit: Int
  private let buffer: ZeroingBuffer?
  private(set) var exceeded = false
  private(set) var outOfMemory = false

  /// About what a 2 560 px JPEG at quality 82 comes to; a larger output grows from there.
  static let initialCapacity = 1_024 * 1_024

  init(limit: Int, initialCapacity: Int = CappedImageOutput.initialCapacity) {
    self.limit = limit
    buffer = ZeroingBuffer(capacity: min(max(initialCapacity, 1), max(limit, 1)))
    outOfMemory = buffer == nil
  }

  func write(_ bytes: UnsafeRawBufferPointer) throws {
    guard let buffer else { throw EncoderOutputError.overLimit }
    if buffer.count + bytes.count > limit {
      exceeded = true
      throw EncoderOutputError.overLimit
    }
    if bytes.count > buffer.free {
      // Doubles the storage, or more when the write asks for it, up to the limit
      let capacity = min(max(buffer.count + bytes.count, buffer.capacity * 2), limit)
      guard buffer.grow(to: capacity) else {
        outOfMemory = true
        throw EncoderOutputError.overLimit
      }
    }
    buffer.append(bytes)
  }

  /// What was written, which the returned `SecretBytes` owns from now on; this output is left
  /// empty and zeroed.
  func detach() -> SecretBytes {
    buffer?.detach() ?? SecretBytes(count: 0) { _ in }
  }

  /// Zeroes what was written.
  func zero() {
    buffer?.zero()
  }
}

/// Zeroes `bytes` through `memset_s`, which the compiler may not drop as a dead store.
func zeroBytes(_ bytes: UnsafeMutableRawBufferPointer) {
  guard let base = bytes.baseAddress, bytes.count > 0 else { return }
  _ = memset_s(base, bytes.count, 0, bytes.count)
}

extension [UInt8] {
  /// Zeroes every byte in place, as `Data.wipe()` does (NyxBlobCrypto), with the same limits: a
  /// copy that shared the storage before the write is out of reach.
  mutating func zeroAll() {
    withUnsafeMutableBytes { zeroBytes($0) }
  }
}
