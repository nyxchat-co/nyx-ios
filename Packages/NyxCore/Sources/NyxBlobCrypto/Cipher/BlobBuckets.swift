/// The size classes of a blob, the rule senders apply before encrypting
/// (`docs/protocols/attachments.md`, "Blob format `nyx-blob-1`"). The port of nyx-android's
/// `data/attachments/crypto/BlobBuckets.kt`, and the same rule as navia-wasm's `blob/buckets.rs`
/// (`padded_size`).
///
/// ```
/// padded_size(L) = 65 536                                          for L <= 65 536
///                = ceil(L / 2^(E-2)) * 2^(E-2),  2^E < L <= 2^(E+1)    otherwise
///                  (never above 104 857 600)
/// ```
///
/// It rounds a length up to one of four sizes per octave, 1.25, 1.5, 1.75 and 2 times `2^E`, with a
/// 64 KiB floor: 65 537 → 81 920, 200 000 → 229 376, 10 000 000 → 10 485 760. The padding is at most
/// a quarter of the length (about 11% on average), and the size an observer sees names one of four
/// classes per octave. The 2 MiB of an organisation image and 10 MiB are classes. The mediator
/// grants an upload only at a class (the `ct_size` of one), so a sender that drifts fails at once;
/// receivers accept any `padded_size ≥ size`, so the format does not change.
public enum BlobBuckets {
  /// The smallest `padded_size`: every length up to it pads to it, one chunk of 64 KiB.
  public static let floor: Int64 = 65_536

  /// `padded_size(length)`.
  ///
  /// No class holds a length above the 100 MiB cap of a descriptor's `padded_size`
  /// (`NyxBlob.maxPaddedSize`), so such a length comes back as it is: above the cap, where every
  /// caller's cap check refuses it. The cap is a class of its own and not a multiple of the step of
  /// its octave, so a length above 100 663 296 and up to the cap pads to the cap.
  ///
  /// - Throws: `BlobArgumentError.length` for a negative length.
  public static func pad(_ length: Int64) throws -> Int64 {
    guard length >= 0 else { throw BlobArgumentError.length }
    if length > NyxBlob.maxPaddedSize { return length }
    if length <= floor { return floor }
    // 2^E < length <= 2^(E+1), so E = ⌊log2(length - 1)⌋: from 16 to 26
    let exponent = Int64.bitWidth - 1 - (length - 1).leadingZeroBitCount
    let step = Int64(1) << (exponent - 2)
    return min((length + step - 1) / step * step, NyxBlob.maxPaddedSize)
  }
}
