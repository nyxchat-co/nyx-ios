import Foundation
import NyxFixtures
import Testing

@testable import NyxBlobCrypto

/// The sources, sinks and positional reads `BlobCipher` takes: in memory and over files, as the
/// attachment store hands them. nyx-android has no test class of its own for these; Kotlin's are
/// the JDK's streams and `BlobRandomAccess.of`, which `BlobCipherTest` runs through.
struct BlobByteStreamsTests {
  private let cipher = BlobCipher()
  private let key = NyxBlobReference.labelled("BlobByteStreamsTests key")

  @Test("should encrypt from one file into another and decrypt back, chunk by chunk")
  func roundTripsThroughFiles() throws {
    // Given content in a file
    var random = SeededRandom(seed: 1)
    let content = random.bytes(200_000)
    let directory = try temporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let plainURL = directory.appending(path: "plain")
    let objectURL = directory.appending(path: "object")
    let openedURL = directory.appending(path: "opened")
    try content.write(to: plainURL)

    // When it is encrypted into a file, and that file decrypted into a third
    let result = try withHandles(reading: plainURL, writing: objectURL) { input, output in
      try cipher.encrypt(
        content: FileByteSource(input),
        output: FileByteSink(output),
        key: key,
        size: Int64(content.count)
      )
    }
    try withHandles(reading: objectURL, writing: openedURL) { input, output in
      try cipher.decrypt(
        input: FileByteSource(input),
        output: FileByteSink(output),
        key: key,
        size: Int64(content.count),
        paddedSize: result.paddedSize,
        digest: result.digest
      )
    }

    // Then
    let objectBytes = try Data(contentsOf: objectURL)
    #expect(Int64(objectBytes.count) == result.ciphertextSize)
    #expect(NyxBlobReference.sha256(objectBytes) == result.digest)
    #expect(try Data(contentsOf: openedURL) == content)
  }

  @Test("should read chunks from a file at their offsets and leave the file's offset alone")
  func readsChunksFromFile() throws {
    // Given a three-chunk object of which only the header and chunk 0 are in the file yet
    var random = SeededRandom(seed: 2)
    let content = random.bytes(150_000)
    let output = DataByteSink()
    let result = try cipher.encrypt(
      content: DataByteSource(content),
      output: output,
      key: key,
      size: Int64(content.count)
    )
    let directory = try temporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let objectURL = directory.appending(path: "object")
    try output.data.prefix(72 + 65_552).write(to: objectURL)
    let handle = try FileHandle(forReadingFrom: objectURL)
    defer { try? handle.close() }
    try handle.seek(toOffset: 5)

    // When
    let reader = try cipher.openChunkReader(
      source: FileRandomAccess(handle),
      key: key,
      size: Int64(content.count),
      paddedSize: result.paddedSize
    )

    // Then the chunk that is there opens, the next one is not there yet, and the offset stayed
    #expect(try reader.readChunk(0) == content.prefix(65_536))
    #expect(throws: BlobEndOfDataError()) { try reader.readChunk(1) }
    #expect(try handle.offset() == 5)

    // and once the rest lands, the same reader reads it
    let appender = try FileHandle(forWritingTo: objectURL)
    try appender.seekToEnd()
    try appender.write(contentsOf: output.data[(72 + 65_552)...])
    try appender.close()
    #expect(try reader.readChunk(2) == content[131_072...])
  }

  @Test("should refuse positional reads outside the bytes held, in memory and in a file")
  func refusesReadsOutsideObject() throws {
    let bytes = Data(0..<10)
    let directory = try temporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let url = directory.appending(path: "bytes")
    try bytes.write(to: url)
    let handle = try FileHandle(forReadingFrom: url)
    defer { try? handle.close() }

    for source in [DataRandomAccess(bytes), FileRandomAccess(handle)] as [any BlobRandomAccess] {
      var four = [UInt8](repeating: 0, count: 4)
      try four.withUnsafeMutableBytes { try source.read(at: 6, into: $0) }
      #expect(four == [6, 7, 8, 9])
      #expect(throws: BlobEndOfDataError()) {
        try four.withUnsafeMutableBytes { try source.read(at: 7, into: $0) }
      }
      #expect(throws: BlobEndOfDataError()) {
        try four.withUnsafeMutableBytes { try source.read(at: -1, into: $0) }
      }
    }
  }

  @Test("should read a slice of data from its own first byte")
  func readsDataSlices() throws {
    // Given slices that do not start at index 0
    let bytes = Data(0..<20)
    let slice = bytes[10..<20]

    // When / Then
    let source = DataByteSource(slice)
    var buffer = [UInt8](repeating: 0, count: 4)
    #expect(try buffer.withUnsafeMutableBytes { try source.read(into: $0) } == 4)
    #expect(buffer == [10, 11, 12, 13])
    var positional = [UInt8](repeating: 0, count: 2)
    try positional.withUnsafeMutableBytes { try DataRandomAccess(slice).read(at: 8, into: $0) }
    #expect(positional == [18, 19])
  }

  @Test("should stream one chunk at a time, whatever the object's length")
  func streamsOneChunkAtATime() throws {
    // Given a five-chunk object
    var random = SeededRandom(seed: 3)
    let content = random.bytes(300_000)
    let sealedOutput = RecordingSink()
    let encryptInput = RecordingSource(DataByteSource(content))

    // When it is encrypted and decrypted
    let result = try cipher.encrypt(
      content: encryptInput,
      output: sealedOutput,
      key: key,
      size: Int64(content.count)
    )
    let decryptInput = RecordingSource(DataByteSource(sealedOutput.data))
    let openedOutput = RecordingSink()
    try cipher.decrypt(
      input: decryptInput,
      output: openedOutput,
      key: key,
      size: Int64(content.count),
      paddedSize: result.paddedSize,
      digest: result.digest
    )

    // Then no read asked for, and no write handed over, more than one chunk
    #expect(openedOutput.data == content)
    #expect(encryptInput.largestRead == NyxBlob.chunkSize)
    #expect(sealedOutput.largestWrite == NyxBlob.chunkSize)
    #expect(decryptInput.largestRead == NyxBlob.ciphertextChunkSize)
    #expect(openedOutput.largestWrite == NyxBlob.chunkSize)
  }

  @Test("should read only the header when a reader opens, and only its chunk for each read")
  func readsOnlyWhatIsNeeded() throws {
    // Given a five-chunk object
    var random = SeededRandom(seed: 4)
    let content = random.bytes(300_000)
    let output = DataByteSink()
    let result = try cipher.encrypt(
      content: DataByteSource(content),
      output: output,
      key: key,
      size: Int64(content.count)
    )
    let source = RecordingAccess(DataRandomAccess(output.data))

    // When
    let reader = try cipher.openChunkReader(
      source: source,
      key: key,
      size: Int64(content.count),
      paddedSize: result.paddedSize
    )
    let headerReads = source.reads
    _ = try reader.readChunk(3)

    // Then
    let chunk3: Range<Int64> = 72 + 3 * 65_552..<72 + 4 * 65_552
    #expect(headerReads == [0..<72])
    #expect(source.reads == [0..<72, chunk3])
  }

  @Test("should end a source with a read of zero bytes")
  func endsWithZero() throws {
    let source = DataByteSource(Data([1, 2, 3]))
    var buffer = [UInt8](repeating: 0, count: 8)
    #expect(try buffer.withUnsafeMutableBytes { try source.read(into: $0) } == 3)
    #expect(try buffer.withUnsafeMutableBytes { try source.read(into: $0) } == 0)
  }

  // MARK: - Helpers

  private func temporaryDirectory() throws -> URL {
    let url = FileManager.default.temporaryDirectory.appending(
      path: "BlobByteStreamsTests-\(UUID().uuidString)",
      directoryHint: .isDirectory
    )
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
  }

  private func withHandles<T>(
    reading input: URL,
    writing output: URL,
    _ body: (FileHandle, FileHandle) throws -> T
  ) throws -> T {
    FileManager.default.createFile(atPath: output.path(percentEncoded: false), contents: nil)
    let reading = try FileHandle(forReadingFrom: input)
    defer { try? reading.close() }
    let writing = try FileHandle(forWritingTo: output)
    defer { try? writing.close() }
    return try body(reading, writing)
  }
}
