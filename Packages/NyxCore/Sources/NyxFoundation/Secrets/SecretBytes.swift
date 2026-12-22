import Foundation

/// Key material held in memory this type owns: a fixed number of bytes in one allocation that is
/// never copied, zeroed through `memset_s` by `wipe()` and again when the value is released.
///
/// nyx-android hands keys around in a `ByteArray` and zeroes it with `fill(0)` once used (the
/// database passphrase in `DatabaseEncryptionHelper.clearPassphrase`, the Navia seed after
/// `open`). A Swift `Data` or `[UInt8]` cannot keep that promise: a copy-on-write value that
/// shares its storage is copied on the write, and only the copy is zeroed. A `SecretBytes` is a
/// reference to its one allocation, so a wipe reaches the bytes wherever the reference went.
///
/// A wipe does not reach a copy made from the bytes inside `withUnsafeBytes(_:)` (a `Data`, a
/// CryptoKit `SymmetricKey`, a C library's own buffer), nor bytes the optimiser leaves in
/// registers or on the stack.
///
/// Not `Sendable`: the bytes are read and wiped without a lock, so a value stays in the isolation
/// domain that made it.
public final class SecretBytes {
  private let storage: UnsafeMutableRawBufferPointer

  /// `count` bytes written by `initializer`, which gets the zeroed buffer to fill.
  ///
  /// - Throws: what `initializer` throws; the buffer is zeroed and freed first.
  public init(
    count: Int,
    initializingWith initializer: (UnsafeMutableRawBufferPointer) throws -> Void
  ) rethrows {
    precondition(count >= 0, "SecretBytes needs a count of zero or more")
    let storage = UnsafeMutableRawBufferPointer.allocate(byteCount: count, alignment: 1)
    zero(storage)
    do {
      try initializer(storage)
    } catch {
      zero(storage)
      storage.deallocate()
      throw error
    }
    self.storage = storage
  }

  /// A copy of `bytes`. The source is left as it is: wiping it is the caller's.
  public convenience init(copying bytes: some ContiguousBytes) {
    let count = bytes.withUnsafeBytes { $0.count }
    self.init(count: count) { buffer in
      bytes.withUnsafeBytes { source in
        guard let base = source.baseAddress, let target = buffer.baseAddress else { return }
        target.copyMemory(from: base, byteCount: source.count)
      }
    }
  }

  deinit {
    zero(storage)
    storage.deallocate()
  }

  /// The number of bytes, which a wipe does not change.
  public var count: Int { storage.count }

  /// Runs `body` on the bytes. A copy `body` makes of them is its own and is out of reach of
  /// `wipe()`; the pointer is valid only while `body` runs.
  public func withUnsafeBytes<Result>(
    _ body: (UnsafeRawBufferPointer) throws -> Result
  ) rethrows -> Result {
    try body(UnsafeRawBufferPointer(storage))
  }

  /// Runs `body`, which may suspend, on the caller's actor with the bytes as a `Data` that refers
  /// to this value's own allocation instead of a copy of it, for an API that takes `Data` (the
  /// Navia seed's `open`). A wipe reaches the `Data`'s bytes, as they are this value's.
  ///
  /// Foundation keeps a `Data` of up to 14 bytes inline, in the value itself, so a secret that
  /// short is copied into the `Data` value, which a wipe does not reach; a longer one, a 32-byte
  /// key, is not copied.
  ///
  /// The `Data` is valid only while `body` runs: `body` must not keep it or hand it to anything
  /// that keeps it. A copy made from it (the copy a mutation makes, the copy an API that takes it
  /// makes) is out of reach of `wipe()`.
  public func withUnsafeData<Result>(
    isolation: isolated (any Actor)? = #isolation,
    _ body: (Data) async throws -> Result
  ) async rethrows -> Result {
    guard let base = storage.baseAddress else { return try await body(Data()) }
    return try await body(Data(bytesNoCopy: base, count: storage.count, deallocator: .none))
  }

  /// Overwrites every byte with zero, in place. The bytes stay allocated, as zeros, until the
  /// value is released.
  public func wipe() {
    zero(storage)
  }
}

/// Zeroes `bytes` through `memset_s`, which the compiler may not drop as a dead store.
private func zero(_ bytes: UnsafeMutableRawBufferPointer) {
  guard let base = bytes.baseAddress, bytes.count > 0 else { return }
  _ = memset_s(base, bytes.count, 0, bytes.count)
}

extension [UInt8] {
  /// Zeroes every byte in place through `memset_s`, which the compiler may not drop as a dead
  /// store. The write reaches the bytes of the array's own buffer only: an array that shares it
  /// with another value is copied on the write, and only the copy is zeroed, so wipe the last
  /// holder of a secret, not a copy of it. Copies made earlier are out of reach.
  public mutating func wipeBytes() {
    withUnsafeMutableBytes { zero($0) }
  }
}

extension Data {
  /// Zeroes every byte in place, as `[UInt8].wipeBytes()` does and with the same limits: a value
  /// that shares its storage with another is copied on the write, and only the copy is zeroed.
  public mutating func wipeBytes() {
    withUnsafeMutableBytes { zero($0) }
  }
}
