import Foundation
import NyxBlobCrypto
import NyxFixtures
import NyxFoundation
import NyxTestSupport
import Testing
import os

@testable import NyxAttachments

/// The port of nyx-android's `VoiceDraftsTest`: `VoiceDrafts` and `VoiceDraft`
/// (`docs/protocols/attachments.md`, "On the device"): a finished recording is guarded, encrypted
/// at once under a fresh key into `attachments/<local uuid>.nyxb`, and its plaintext deleted, also
/// when anything fails or the work is cancelled; the draft keeps the key in memory, gives it to a
/// send, and on `VoiceDraft.discard()` deletes the file and zeroes the key. The app lock does the
/// same to every draft (`VoiceDrafts.discardAll()`), and a note finalised across a lock or while
/// the session is locked is not kept. A draft's file is held from the sweep while the draft lives;
/// one a dead process left is an orphan the next process's sweep deletes.
struct VoiceDraftsTests {
  private let folder = TemporaryFolder("NyxVoiceDraftsTests")
  private let world = World()
  private let files: TestMediaFiles

  init() {
    let world = world
    files = TestMediaFiles(noBackup: folder.url.appending(path: "no_backup")) {
      world.referenced
    }
  }

  /// The file store of the next process, with no hold yet.
  private func nextProcessStore() -> TestMediaFiles {
    let world = world
    return TestMediaFiles(noBackup: files.noBackup) { world.referenced }
  }

  private func drafts(
    newKey: @escaping @Sendable () -> SecretBytes = {
      SecretBytes(copying: (0..<NyxBlob.keySize).map { (index: Int) -> UInt8 in UInt8(index + 1) })
    }
  ) -> VoiceDrafts {
    let world = world
    return VoiceDrafts(
      files: files, sessionOpen: { world.sessionOpen },
      newKey: {
        world.onNewKey()
        let key = newKey()
        world.add(key)
        return key
      })
  }

  private func recording(
    _ bytes: [UInt8] = TestMp4.file(), durationMs: Int64 = 7_400, waveform: [UInt8] = [3, 90, 200]
  ) throws -> VoiceRecording {
    let file = try files.newTmpFile()
    try Data(bytes).write(to: file)
    return VoiceRecording(file: file, durationMs: durationMs, waveform: waveform)
  }

  private func ready(_ recording: VoiceRecording? = nil, drafts: VoiceDrafts? = nil) async throws
    -> VoiceDraft
  {
    let result = try await (drafts ?? self.drafts()).finalise(recording ?? self.recording())
    guard case .ready(let draft) = result else {
      Issue.record("\(result)")
      throw TestFailure("not ready")
    }
    return draft
  }

  private func file(_ draft: VoiceDraft) -> URL {
    files.attachments.appending(path: draft.localFile)
  }

  private var attachmentNames: [String] { TestMediaFiles.names(files.attachments) }
  private var tmpNames: [String] { TestMediaFiles.names(files.tmp) }

  private static func exists(_ url: URL) -> Bool {
    FileManager.default.fileExists(atPath: url.path(percentEncoded: false))
  }

  private static func failure(_ result: VoiceDraftResult) -> VoiceDraftFailure? {
    if case .failed(let reason) = result { return reason }
    return nil
  }

  /// No draft holds a name in the file store any more.
  private func expectNoHold(sourceLocation: SourceLocation = #_sourceLocation) {
    #expect(files.held.isEmpty, sourceLocation: sourceLocation)
  }

  private func taken(_ draft: VoiceDraft, sourceLocation: SourceLocation = #_sourceLocation)
    throws -> VoiceDraft.Taken
  {
    try #require(draft.take(), "the draft was not taken", sourceLocation: sourceLocation)
  }

  // MARK: - Finalise

  @Test(
    "should encrypt the note into a new attachment file under a fresh key and delete the plaintext")
  func encryptsUnderAFreshKey() async throws {
    // Given
    let plaintext = TestMp4.file(
      mdat: (0..<5_000).map { (index: Int) -> UInt8 in UInt8(index % 251) })
    let recording = try recording(plaintext)

    // When
    let draft = try await ready(recording)

    // Then - a .nyxb under attachments/ named by a random local id, and no plaintext anywhere
    #expect(draft.localFile.hasSuffix(".nyxb"))
    #expect(Self.exists(file(draft)))
    #expect(!Self.exists(recording.file))
    #expect(tmpNames.isEmpty)
    #expect(attachmentNames == [draft.localFile])

    // ...the object as it goes on the wire: the padded size, its length, and it decrypts under
    // the key
    let taken = try taken(draft)
    #expect(taken.size == Int64(plaintext.count))
    #expect(taken.paddedSize == (try BlobBuckets.pad(Int64(plaintext.count))))
    #expect(
      Int64(try Data(contentsOf: file(draft)).count)
        == (try NyxBlob.ciphertextSize(paddedSize: taken.paddedSize)))
    let decrypted = DataByteSink()
    try await taken.key.withUnsafeData { key in
      try BlobCipher().decrypt(
        input: DataByteSource(try Data(contentsOf: file(draft))), output: decrypted, key: key,
        size: taken.size, paddedSize: taken.paddedSize, digest: taken.digest)
    }
    #expect([UInt8](decrypted.data) == plaintext)
    #expect(Self.bytes(try #require(world.keys.first)) == Self.bytes(taken.key))
    #expect(world.keys.count == 1)

    // ...and what the composer shows
    #expect(draft.durationMs == 7_400)
    #expect(draft.waveform == [3, 90, 200])
  }

  @Test("should use a fresh key for every note")
  func freshKeyForEveryNote() async throws {
    // Given - the platform's key source
    let drafts = VoiceDrafts(files: files, sessionOpen: { true })

    // When
    let first = try await ready(drafts: drafts)
    let second = try await ready(drafts: drafts)

    // Then
    #expect(Self.bytes(try taken(first).key) != Self.bytes(try taken(second).key))
    #expect(first.localFile != second.localFile)
  }

  @Test("should refuse a note the guard refuses, keeping nothing")
  func refusesWhatTheGuardRefuses() async throws {
    // Given - the clock in mvhd, and a udta box
    let stamped = try recording(TestMp4.file(mvhd: TestMp4.mvhd(creation: 3_874_127_238)))
    let located = try recording(
      TestMp4.insertInto(
        TestMp4.file(), "moov",
        TestMp4.container("udta", TestMp4.box("©xyz", Array("+48.85+002.29/".utf8)))))

    // When / Then
    for recording in [stamped, located] {
      #expect(Self.failure(try await drafts().finalise(recording)) == .guardRejected)
      #expect(!Self.exists(recording.file))
    }
    #expect(attachmentNames.isEmpty)
    #expect(world.keys.isEmpty, "no key was made for either")
    expectNoHold()
  }

  @Test("should refuse a duration or a waveform the descriptor does not take, keeping nothing")
  func refusesWhatTheDescriptorDoesNotTake() async throws {
    let cases = [
      try recording(durationMs: 0),
      try recording(durationMs: 1_800_001),
      try recording(waveform: []),
      try recording(waveform: [UInt8](repeating: 0, count: 101)),
    ]

    for recording in cases {
      #expect(Self.failure(try await drafts().finalise(recording)) == .invalid)
      #expect(!Self.exists(recording.file))
    }
    #expect(attachmentNames.isEmpty)
  }

  @Test(
    "should delete the plaintext and the partial file and zero the key when the ciphertext cannot be written"
  )
  func cleansUpWhenTheCiphertextCannotBeWritten() async throws {
    // Given - attachments/ is a file, so nothing can be written under it
    try FileManager.default.createDirectory(at: files.noBackup, withIntermediateDirectories: true)
    try Data("not a directory".utf8).write(to: files.attachments)
    let recording = try recording()

    // When
    let result = try await drafts().finalise(recording)

    // Then
    #expect(Self.failure(result) == .storage)
    #expect(!Self.exists(recording.file))
    #expect(Self.isZero(try #require(world.keys.first)))
    #expect(world.keys.count == 1)
    expectNoHold()
  }

  @Test(
    "should delete the plaintext and the partial file and zero the key when the encryption throws")
  func cleansUpWhenTheEncryptionThrows() async throws {
    // Given - a key the cipher refuses
    let recording = try recording()

    // When
    await #expect(throws: BlobArgumentError.self) {
      _ = try await drafts(newKey: { SecretBytes(copying: [UInt8](repeating: 9, count: 31)) })
        .finalise(recording)
    }

    // Then
    #expect(!Self.exists(recording.file))
    #expect(attachmentNames.isEmpty)
    #expect(Self.isZero(try #require(world.keys.first)))
    #expect(world.keys.count == 1)
    expectNoHold()
  }

  @Test(
    "should delete the plaintext and the partial file and zero the key when cancelled while encrypting"
  )
  func cleansUpWhenCancelled() async throws {
    // Given - the caller is cancelled as the key is made, before the first read
    let recording = try recording(TestMp4.file(mdat: [UInt8](repeating: 1, count: 300_000)))
    let job = OSAllocatedUnfairLock<Task<VoiceDraftResult, any Error>?>(initialState: nil)
    world.setOnNewKey { job.withLock { $0 }?.cancel() }
    let drafts = drafts()

    // When
    let task = Task {
      while job.withLock({ $0 }) == nil { await Task.yield() }
      return try await drafts.finalise(recording)
    }
    job.withLock { $0 = task }
    let result = await task.result

    // Then
    #expect(throws: CancellationError.self) { try result.get() }
    #expect(!Self.exists(recording.file))
    #expect(attachmentNames.isEmpty)
    #expect(Self.isZero(try #require(world.keys.first)))
    #expect(world.keys.count == 1)
    expectNoHold()
  }

  // MARK: - The draft

  @Test("should delete the file and zero the key when discarded")
  func discardDeletesAndZeroes() async throws {
    // Given
    let draft = try await ready()
    let key = try #require(world.keys.first)
    #expect(!Self.isZero(key))

    // When
    draft.discard()

    // Then
    #expect(!Self.exists(file(draft)))
    #expect(Self.isZero(key))
    #expect(draft.take() == nil, "a discarded draft cannot be sent")
    expectNoHold()
    draft.discard()
  }

  @Test("should hand a send the key and leave the file to the row once it is stored")
  func handsASendTheKey() async throws {
    // Given
    let draft = try await ready()
    let key = try #require(world.keys.first)

    // When - the rows are stored
    let taken = try taken(draft)
    #expect(draft.take() == nil, "one send at a time")
    try draft.sent()

    // Then - the draft's own key goes, and a discard leaves the row's file alone
    #expect(Self.isZero(key))
    #expect(!Self.isZero(taken.key), "the row's copy")
    draft.discard()
    #expect(Self.exists(file(draft)))
    #expect(draft.take() == nil)
  }

  @Test("should give the draft back when the rows are not stored")
  func givesTheDraftBack() async throws {
    // Given
    let draft = try await ready()
    _ = draft.take()

    // When
    try draft.notSent()

    // Then - it can be sent again, or discarded
    #expect(Self.exists(file(draft)))
    _ = try taken(draft)
  }

  @Test(
    "should discard a draft whose send fails after a discard came meanwhile, and keep one whose send succeeded"
  )
  func discardMeanwhile() async throws {
    // Given - two drafts being sent, each discarded meanwhile
    let failing = try await ready()
    let succeeding = try await ready()
    _ = failing.take()
    _ = succeeding.take()
    failing.discard()
    succeeding.discard()
    #expect(
      Self.exists(file(failing)) && Self.exists(file(succeeding)),
      "nothing goes while the rows are being stored")

    // When
    try failing.notSent()
    try succeeding.sent()

    // Then
    #expect(!Self.exists(file(failing)))
    #expect(Self.isZero(world.keys[0]))
    #expect(Self.exists(file(succeeding)))
  }

  @Test("should not send a draft whose file is gone, and zero its key")
  func noSendWhenTheFileIsGone() async throws {
    // Given
    let draft = try await ready()
    let key = try #require(world.keys.first)
    try FileManager.default.removeItem(at: file(draft))

    // When / Then
    #expect(draft.take() == nil)
    #expect(Self.isZero(key))
    #expect(draft.take() == nil)
  }

  @Test("should refuse sent and notSent on a draft not being sent")
  func refusesOutsideASend() async throws {
    let draft = try await ready()

    #expect(throws: VoiceDraftStateError.self) { try draft.sent() }
    #expect(throws: VoiceDraftStateError.self) { try draft.notSent() }
  }

  // MARK: - The app lock

  @Test("should zero every draft's key and delete its file at the lock")
  func lockZeroesEveryDraft() async throws {
    // Given - two drafts the composer holds, and one it discarded already
    let drafts = drafts()
    let first = try await ready(drafts: drafts)
    let second = try await ready(drafts: drafts)
    let discarded = try await ready(drafts: drafts)
    discarded.discard()

    // When
    drafts.discardAll()

    // Then
    #expect(world.keys.allSatisfy(Self.isZero))
    #expect(attachmentNames.isEmpty)
    #expect(first.take() == nil)
    #expect(second.take() == nil)
    expectNoHold()
    drafts.discardAll()
  }

  @Test(
    "should let a draft being sent at the lock go when its rows are not stored, and stay with its message when they are"
  )
  func lockDuringASend() async throws {
    // Given - two drafts being sent as the app locks
    let drafts = drafts()
    let failing = try await ready(drafts: drafts)
    let succeeding = try await ready(drafts: drafts)
    _ = failing.take()
    let taken = try taken(succeeding)

    // When
    drafts.discardAll()
    #expect(
      Self.exists(file(failing)) && Self.exists(file(succeeding)),
      "nothing goes while the rows are being stored")
    try failing.notSent()
    try succeeding.sent()
    world.reference(succeeding.localFile)

    // Then - the one not stored is gone; the message owns the other, which the sweep keeps
    #expect(!Self.exists(file(failing)))
    #expect(Self.isZero(world.keys[0]))
    #expect(Self.isZero(world.keys[1]))
    #expect(!Self.isZero(taken.key), "the row's copy")
    files.armNextSweep()
    #expect(files.sweepOrphanedFiles() == 0)
    #expect(Self.exists(file(succeeding)))
  }

  @Test("should keep nothing of a note being encrypted when the app locks")
  func lockDuringTheEncryption() async throws {
    // Given - the lock comes as the key is made, with a PIN right after it
    let drafts = drafts()
    let recording = try recording()
    world.setOnNewKey { drafts.discardAll() }

    // When
    let result = try await drafts.finalise(recording)

    // Then - no draft, no file, no plaintext, the key zeroed
    #expect(Self.failure(result) == .locked)
    #expect(!Self.exists(recording.file))
    #expect(attachmentNames.isEmpty)
    #expect(Self.isZero(try #require(world.keys.first)))
    #expect(world.keys.count == 1)
    expectNoHold()
  }

  @Test("should keep nothing of a note whose session locks before it is handed over")
  func sessionLocksDuringTheEncryption() async throws {
    // Given - the session locks while the note is encrypted, its cleanup not yet run
    let recording = try recording()
    let world = world
    world.setOnNewKey { world.sessionOpen = false }

    // When
    let result = try await drafts().finalise(recording)

    // Then
    #expect(Self.failure(result) == .locked)
    #expect(!Self.exists(recording.file))
    #expect(attachmentNames.isEmpty)
    #expect(Self.isZero(try #require(world.keys.first)))
    #expect(world.keys.count == 1)
    expectNoHold()
  }

  @Test("should not encrypt a note while the session is locked, deleting its plaintext")
  func noEncryptionWhileLocked() async throws {
    // Given - a recording a stop handed over as the app locked
    world.sessionOpen = false
    let recording = try recording()

    // When
    let result = try await drafts().finalise(recording)

    // Then
    #expect(Self.failure(result) == .locked)
    #expect(!Self.exists(recording.file))
    #expect(attachmentNames.isEmpty)
    #expect(world.keys.isEmpty, "no key was made")
  }

  // MARK: - The sweep

  @Test(
    "should keep a draft's file from the sweep while it lives, also one made after the lock armed it"
  )
  func sweepKeepsALiveDraft() async throws {
    // Given - the sweep armed, as at a lock and at the start of a process, then a draft made
    // before the PIN's sweep runs, and one sent
    files.armNextSweep()
    let open = try await ready()
    let sent = try await ready()
    _ = sent.take()
    try sent.sent()
    world.reference(sent.localFile)

    // When - the PIN's sweep, once Navia is open
    let deleted = files.sweepOrphanedFiles()

    // Then - both stay, and the draft can still be sent
    #expect(deleted == 0)
    #expect(Self.exists(file(open)))
    #expect(Self.exists(file(sent)))
    _ = try taken(open)
  }

  @Test("should end a draft's hold once it is sent, leaving its file to the rows")
  func holdEndsOnceSent() async throws {
    // Given - one draft sent, whose row this test does not name, and one being sent
    let sent = try await ready()
    _ = sent.take()
    try sent.sent()
    let sending = try await ready()
    _ = sending.take()

    // When
    files.armNextSweep()
    files.sweepOrphanedFiles()

    // Then - the sent one is the rows' to keep now; the one being sent is still held
    #expect(!Self.exists(file(sent)))
    #expect(Self.exists(file(sending)))
  }

  @Test(
    "should leave the draft of a process that died to the next process's sweep, and keep one a row names"
  )
  func nextProcessSweeps() async throws {
    // Given - one draft the process died with, one sent
    let dropped = try await ready()
    let sent = try await ready()
    _ = sent.take()
    try sent.sent()
    world.reference(sent.localFile)

    // When - the next process's first sweep
    let deleted = nextProcessStore().sweepOrphanedFiles()

    // Then
    #expect(deleted == 1)
    #expect(!Self.exists(file(dropped)))
    #expect(Self.exists(file(sent)))
  }

  // MARK: - Helpers

  private static func bytes(_ key: SecretBytes) -> [UInt8] {
    key.withUnsafeBytes { [UInt8]($0) }
  }

  private static func isZero(_ key: SecretBytes) -> Bool {
    bytes(key).allSatisfy { $0 == 0 }
  }

  /// What the tests set and read across the store's and the drafts' closures.
  ///
  /// `@unchecked Sendable`: every field is behind `lock`; the keys are only read and wiped.
  private final class World: @unchecked Sendable {
    private let lock = NSLock()
    private var referencedNames: [String] = []
    private var made: [SecretBytes] = []
    private var open = true
    private var newKeyHook: @Sendable () -> Void = {}

    var referenced: [String] { lock.withLock { referencedNames } }
    var keys: [SecretBytes] { lock.withLock { made } }

    /// Whether a session a PIN opened runs unlocked.
    var sessionOpen: Bool {
      get { lock.withLock { open } }
      set { lock.withLock { open = newValue } }
    }

    func reference(_ name: String) {
      lock.withLock { referencedNames.append(name) }
    }

    func add(_ key: SecretBytes) {
      lock.withLock { made.append(key) }
    }

    func setOnNewKey(_ hook: @escaping @Sendable () -> Void) {
      lock.withLock { newKeyHook = hook }
    }

    func onNewKey() {
      lock.withLock { newKeyHook }()
    }
  }
}
