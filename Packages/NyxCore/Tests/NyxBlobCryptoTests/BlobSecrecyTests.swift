import Foundation
import Testing

@testable import NyxBlobCrypto

/// What the blob types promise about their secrets: no key, digest or content in a description, a
/// mirror or an error, the zeroing helper, and the constant-time comparison. nyx-android keeps the
/// digest out of `EncryptedBlob.toString` and `BlobVerifier.toString`, and the codes alone in
/// `BlobFormatException`'s message; Swift also reflects stored properties, so the mirrors are
/// pinned too.
struct BlobSecrecyTests {
  private let cipher = BlobCipher()
  private let key = Data(repeating: 0xAB, count: 32)

  @Test("should keep the digest out of an encrypted blob's description and mirror")
  func encryptedBlobHidesDigest() throws {
    let result = try cipher.encrypt(
      content: DataByteSource(Data(count: 10)),
      output: DataByteSink(),
      key: key,
      size: 10
    )

    #expect(
      String(describing: result)
        == "EncryptedBlob(size=10, paddedSize=65536, ciphertextSize=65624)"
    )
    #expect(
      Mirror(reflecting: result).children.map(\.label) == ["size", "paddedSize", "ciphertextSize"]
    )
    #expect(!dumped(result).contains("digest"))
  }

  @Test("should keep the key and the digest out of a verifier's and a reader's description")
  func verifierAndReaderHideSecrets() throws {
    let output = DataByteSink()
    let result = try cipher.encrypt(
      content: DataByteSource(Data(count: 10)),
      output: output,
      key: key,
      size: 10
    )
    let verifier = try BlobVerifier(key: key, size: 10, paddedSize: 10, digest: result.digest)
    let reader = try cipher.openChunkReader(
      source: DataRandomAccess(output.data),
      key: key,
      size: 10,
      paddedSize: 10
    )

    #expect(String(describing: verifier) == "BlobVerifier(received=0, ciphertextSize=98)")
    #expect(Mirror(reflecting: verifier).children.map(\.label) == ["received", "ciphertextSize"])
    #expect(String(describing: reader) == "BlobChunkReader(size=10, paddedSize=10, chunkCount=1)")
    #expect(
      Mirror(reflecting: reader).children.map(\.label) == ["size", "paddedSize", "chunkCount"]
    )
    for text in [dumped(verifier), dumped(reader)] {
      #expect(!text.contains("key"))
      #expect(!text.contains("digest"))
      #expect(!text.contains("header"))
    }
  }

  @Test("should describe a format error by its code and chunk only")
  func formatErrorDescribesCodeOnly() {
    #expect(String(describing: BlobFormatError(.truncated)) == "truncated")
    #expect(
      String(describing: BlobFormatError(.chunkAuthentication, chunkIndex: 3))
        == "chunk_authentication at chunk 3"
    )
    #expect(BlobFormatError.Reason.allCases.allSatisfy { $0.code == $0.rawValue })
  }

  @Test("should zero data and byte arrays in place")
  func wipesInPlace() {
    var data = Data(repeating: 0x5A, count: 64)
    data.wipe()
    #expect(data == Data(count: 64))

    var bytes = [UInt8](repeating: 0x5A, count: 64)
    bytes.wipe()
    #expect(bytes == [UInt8](repeating: 0, count: 64))

    var empty = Data()
    empty.wipe()
    #expect(empty.isEmpty)
  }

  @Test("should compare bytes by every byte and refuse different lengths")
  func comparesInConstantTime() {
    let bytes = Data(0..<32)
    #expect(constantTimeEquals(bytes, Data(0..<32)))
    #expect(!constantTimeEquals(bytes, Data(0..<31)))
    for index in [0, 15, 31] {
      var other = bytes
      other[index] ^= 0x01
      #expect(!constantTimeEquals(bytes, other), "byte \(index)")
    }
    #expect(constantTimeEquals(Data(), [UInt8]()))
  }

  private func dumped(_ value: some Any) -> String {
    var text = ""
    dump(value, to: &text)
    return text
  }
}
