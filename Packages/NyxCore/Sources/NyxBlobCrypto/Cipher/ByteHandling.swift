import Foundation

// The byte helpers of the blob code: zeroing key material and plaintext where nyx-android calls
// `fill(0)`, and comparing secrets in constant time where it calls `MessageDigest.isEqual`.

extension Data {
  /// Overwrites every byte with zero, in place, through `memset_s`, which the compiler may not
  /// drop as a dead store: what nyx-android's `ByteArray.fill(0)` does for keys and plaintext.
  ///
  /// Swift cannot promise that no other copy of the bytes is left. A `Data` that shares its
  /// storage with another value is copied on this write, and only the copy is zeroed, so wipe a
  /// value before handing out slices of it. Copies CryptoKit makes inside its own calls, values it
  /// returns by value (a `HashedAuthenticationCode`), the storage of a `SymmetricKey`, and bytes
  /// the optimiser leaves in registers or on the stack are out of reach too.
  public mutating func wipe() {
    withUnsafeMutableBytes { zero($0) }
  }
}

extension [UInt8] {
  /// Overwrites every byte with zero, in place, as `Data.wipe()` does, with the same limits.
  mutating func wipe() {
    withUnsafeMutableBytes { zero($0) }
  }
}

private func zero(_ bytes: UnsafeMutableRawBufferPointer) {
  guard let base = bytes.baseAddress else { return }
  _ = memset_s(base, bytes.count, 0, bytes.count)
}

/// Whether `first` and `second` hold the same bytes, in a time that depends on their lengths
/// only: nyx-android's `MessageDigest.isEqual`, which also answers false at once for different
/// lengths.
func constantTimeEquals(_ first: some ContiguousBytes, _ second: some ContiguousBytes) -> Bool {
  first.withUnsafeBytes { first in
    second.withUnsafeBytes { second in
      guard first.count == second.count else { return false }
      var difference: UInt8 = 0
      for index in 0..<first.count {
        difference |= first[index] ^ second[index]
      }
      return difference == 0
    }
  }
}

/// Whether every byte of `bytes` is zero, looking at all of them whatever it finds: nyx-android's
/// `ByteArray.isZero(from, to)`, the padding check.
func isAllZero(_ bytes: UnsafeRawBufferPointer) -> Bool {
  var bits: UInt8 = 0
  for byte in bytes {
    bits |= byte
  }
  return bits == 0
}
