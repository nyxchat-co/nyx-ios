import Foundation
@preconcurrency import Navia
import NyxDomain
import NyxFoundation
import NyxProtocol
import NyxTestSupport
import Testing

@testable import NyxNavia

/// The port of nyx-android's `NaviaRepositoryImplTest`, over a `NaviaManager` of `FakeNavia`
/// instances where Android mocks the manager, and the rest of the repository's mapping. No error
/// carries the failure's text or the failure as its cause, only its type: Navia's text can quote
/// DIDs, and callers log these errors.
///
/// `a CancellationException from the manager propagates out of every operation` becomes `a
/// cancelled caller gets each operation's error with the CancellationError as its cause`: the
/// repository's members do not throw.
@Suite(.timeLimit(.minutes(1)))
struct NaviaRepositoryImplTests {
  private let navia = FakeNavia()
  private let keyGate: KeyGate
  private let folder = TemporaryFolder("NyxNaviaRepositoryTests")
  private let manager: NaviaManager
  private let repository: NaviaRepositoryImpl

  init() {
    let keyGate = KeyGate.opened(.testKeys(naviaSeed: NaviaFixture.seed))
    self.keyGate = keyGate
    manager = NaviaManager(
      keyGate: keyGate,
      mediatorOrigin: NaviaFixture.mediatorOrigin, storage: NaviaStorage(directory: folder.url),
      makeInterface: navia.factory, queue: navia.queue, log: RecordingLogSink().log(.navia))
    repository = NaviaRepositoryImpl(naviaManager: manager)
  }

  /// One repository operation, with the manager method it calls, the kind and text of its own
  /// error, and its result reduced to its error.
  private struct Operation: Sendable {
    let name: String
    let method: String
    let kind: AppError.Kind
    let prefix: String
    let call: @Sendable (NaviaRepositoryImpl) async -> AppError?
  }

  private static let operations = [
    Operation(
      name: "generateDID", method: "generateDid", kind: .generalError,
      prefix: "Failed to generate DID: "
    ) {
      appError(await $0.generateDID(serviceEndpoint: NaviaFixture.serviceEndpoint, routingKeys: []))
    },
    Operation(
      name: "packRouted", method: "packRouted", kind: .generalError,
      prefix: "Failed to pack message: "
    ) {
      appError(
        await $0.packRouted(
          NaviaFixture.plaintext, senderDID: NaviaFixture.ownDID,
          recipientDID: NaviaFixture.peerDID))
    },
    Operation(
      name: "storeSecureData", method: "insert", kind: .databaseError,
      prefix: "Failed to store data: "
    ) {
      appError(
        await $0.storeSecureData(
          category: NaviaFixture.category, key: NaviaFixture.key, value: NaviaFixture.storedValue))
    },
    Operation(
      name: "getSecureData", method: "get", kind: .databaseError,
      prefix: "Failed to retrieve data: "
    ) {
      appError(await $0.getSecureData(category: NaviaFixture.category, key: NaviaFixture.key))
    },
    Operation(
      name: "updateSecureData", method: "update", kind: .databaseError,
      prefix: "Failed to update data: "
    ) {
      appError(
        await $0.updateSecureData(
          category: NaviaFixture.category, key: NaviaFixture.key, value: NaviaFixture.storedValue))
    },
    Operation(
      name: "removeSecureData", method: "remove", kind: .databaseError,
      prefix: "Failed to remove data: "
    ) {
      appError(await $0.removeSecureData(category: NaviaFixture.category, key: NaviaFixture.key))
    },
  ]

  /// What Navia's error says: a DID and the store's own words.
  private static let naviaText = "askar has no key for \(NaviaFixture.peerDID)"

  /// `error` holds none of `naviaText` and no cause.
  private func expectNoNaviaText(_ error: AppError?, _ operation: String) {
    let message = error?.message ?? ""
    #expect(!message.contains("did:"), "\(operation) error carries Navia's text: \(message)")
    #expect(!message.contains("askar"), "\(operation) error carries Navia's text: \(message)")
    #expect(error?.cause == nil, "\(operation) error keeps the failure as its cause")
  }

  @Test("a PackingError from the manager still maps to a cryptoError")
  func packingError() async {
    let failure = DidCommError.PackingError(message: "Packing error: unknown recipient")
    navia.setBehaviour("packRouted") { _ in throw failure }

    let result = await repository.packRouted(
      NaviaFixture.plaintext, senderDID: NaviaFixture.ownDID, recipientDID: NaviaFixture.peerDID)

    let error = appError(result)
    #expect(error?.kind == .cryptoError)
    #expect(error?.message == "Message encryption failed: PackingError")
    #expect(error?.cause == nil)
  }

  @Test("a recipient on another mediator is a validation error naming no DID")
  func foreignMediator() async {
    navia.routedServiceEndpoint = "https://other-mediator.example/didcomm"

    let result = await repository.packRouted(
      NaviaFixture.plaintext, senderDID: NaviaFixture.ownDID, recipientDID: NaviaFixture.peerDID)

    let error = appError(result)
    #expect(error?.kind == .validationError)
    #expect(error?.message == "Recipient names another mediator")
    #expect(error?.cause == nil)
  }

  @Test("a recipient with no mediator in its DID document is a validation error by case only")
  func notRoutable() async {
    let failure = DidCommError.NotRoutable(message: "not routable: \(NaviaFixture.peerDID)")
    navia.setBehaviour("packRouted") { _ in throw failure }

    let result = await repository.packRouted(
      NaviaFixture.plaintext, senderDID: NaviaFixture.ownDID, recipientDID: NaviaFixture.peerDID)

    let error = appError(result)
    #expect(error?.kind == .validationError)
    #expect(error?.message == "Recipient is not routable: NotRoutable")
    #expect(error?.cause == nil)
  }

  @Test("a sender-not-proven, expired or not-yet-valid verdict maps to a decryption failure")
  func verdictsMapToCryptoError() {
    let cases: [DidCommError] = [
      .SenderNotProven(message: "m"), .Expired(message: "m"), .NotYetValid(message: "m"),
    ]
    for failure in cases {
      let error = NaviaRepositoryImpl.mapNaviaError(failure)
      #expect(error.kind == .cryptoError)
      #expect(error.message == "Message decryption failed: \(failure.caseName)")
    }
  }

  @Test("a DatabaseError from the manager still maps to a databaseError on read")
  func databaseErrorOnRead() async {
    let failure = DidCommError.DatabaseError(message: "Database error: locked")
    navia.setBehaviour("get") { _ in throw failure }

    let result = await repository.getSecureData(
      category: NaviaFixture.category, key: NaviaFixture.key)

    let error = appError(result)
    #expect(error?.kind == .databaseError)
    #expect(error?.message == "Navia database error: DatabaseError")
    #expect(error?.cause == nil)
  }

  @Test(
    "a busy or full Navia store refuses as the database does, and the error keeps none of its text",
    arguments: [
      ("(code: 5) database is locked", "DatabaseBusyError"),
      ("(code: 13) database or disk is full", "StorageUnavailableError"),
      ("(code: 1) no such table: items", nil),
    ] as [(String, String?)])
  func busyOrFullStore(sqlite: String, refusal: String?) async {
    let failure = DidCommError.DatabaseError(
      message: "Database error: Backend error\nCaused by: error returned from database: \(sqlite)")
    navia.setBehaviour("get") { _ in throw failure }
    func name(_ error: any Error) -> String? {
      databaseRefusal(in: error).map { String(describing: type(of: $0)) }
    }

    let result = await repository.getSecureData(
      category: NaviaFixture.category, key: NaviaFixture.key)

    let error = appError(result)
    #expect(error.map(name) == .some(refusal))
    // As thrown by the manager to a caller that does not go through the repository
    #expect(name(failure) == refusal)
    #expect(!String(reflecting: error).contains("returned from database"))
  }

  @Test("a cancelled caller gets each operation's error with the CancellationError as its cause")
  func cancellation() async throws {
    try await manager.initialize()
    navia.clearCalls()

    for operation in Self.operations {
      let error = await Task { [repository] in
        withUnsafeCurrentTask { $0?.cancel() }
        return await operation.call(repository)
      }.value

      #expect(error?.kind == operation.kind, "\(operation.name)")
      #expect(error?.message == "\(operation.prefix)CancellationError", "\(operation.name)")
      #expect(error?.cause is CancellationError, "\(operation.name) lost the cancellation")
    }
    #expect(navia.callNames.isEmpty)
  }

  @Test(
    "every DidCommException kind maps to its AppError kind with the type and none of Navia's text",
    arguments: [
      (
        DidCommError.DatabaseError(message: Self.naviaText), AppError.Kind.databaseError,
        "Navia database error: DatabaseError"
      ),
      (
        .ParsingError(message: Self.naviaText), .validationError,
        "Invalid data format: ParsingError"
      ),
      (
        .DidGenerationError(message: Self.naviaText), .cryptoError,
        "DID generation failed: DidGenerationError"
      ),
      (
        .PackingError(message: Self.naviaText), .cryptoError,
        "Message encryption failed: PackingError"
      ),
      (
        .UnpackingError(message: Self.naviaText), .cryptoError,
        "Message decryption failed: UnpackingError"
      ),
      (
        .ValidationError(message: Self.naviaText), .validationError,
        "Validation failed: ValidationError"
      ),
      (
        .GeneralError(message: Self.naviaText), .generalError,
        "Navia operation failed: GeneralError"
      ),
    ])
  func didCommErrorMapping(failure: DidCommError, kind: AppError.Kind, message: String) async {
    for operation in Self.operations {
      navia.setBehaviour(operation.method) { _ in throw failure }

      let error = await operation.call(repository)

      #expect(error?.kind == kind, "\(operation.name)")
      #expect(error?.message == message, "\(operation.name)")
      expectNoNaviaText(error, operation.name)
      navia.setBehaviour(operation.method, nil)
    }
  }

  @Test(
    "any other exception maps to the operation's AppError kind with the type and none of its text")
  func otherExceptions() async {
    for operation in Self.operations {
      navia.setBehaviour(operation.method) { _ in throw IllegalStateException(Self.naviaText) }

      let error = await operation.call(repository)

      #expect(error?.kind == operation.kind, "\(operation.name)")
      #expect(error?.message == "\(operation.prefix)IllegalStateException", "\(operation.name)")
      expectNoNaviaText(error, operation.name)
      navia.setBehaviour(operation.method, nil)
    }
  }

  @Test("a closed key gate maps to the operation's own error, with the type of the refusal")
  func otherFailures() async {
    // A cold manager behind a closed key gate: every lazy operation is refused at the open
    keyGate.close()

    for operation in Self.operations {
      let error = await operation.call(repository)

      #expect(error?.kind == operation.kind, "\(operation.name)")
      #expect(
        error?.message == "\(operation.prefix)KeyGateClosedError", "\(operation.name)")
      #expect(error?.cause == nil, "\(operation.name)")
    }
  }

  @Test("a failed open reaches every operation by the type of the initialization failure")
  func failedOpen() async {
    navia.setBehaviour("open") { _ in
      throw DidCommError.DatabaseError(message: Self.naviaText)
    }

    for operation in Self.operations {
      let error = await operation.call(repository)

      #expect(error?.kind == operation.kind, "\(operation.name)")
      #expect(
        error?.message == "\(operation.prefix)NaviaInitializationError", "\(operation.name)")
      expectNoNaviaText(error, operation.name)
    }
  }

  @Test(
    "getSecureData reads a DidCommError saying not found, in any case, as nil",
    arguments: [
      DidCommError.DatabaseError(message: "Database error: Item not found"),
      .DatabaseError(message: "NOT FOUND"),
      .GeneralError(message: "Entry Not Found"),
      .ParsingError(message: "not found"),
    ])
  func notFoundReadsAsNil(failure: DidCommError) async {
    navia.setBehaviour("get") { _ in throw failure }

    let result = await repository.getSecureData(
      category: NaviaFixture.category, key: NaviaFixture.key)

    guard case .success(let value) = result else {
      Issue.record("expected a success, got an error")
      return
    }
    #expect(value == nil)
  }

  @Test(
    "getSecureData maps a DidCommError that does not say not found",
    arguments: [
      // A Greek omicron, which no case folding of Kotlin's turns into an o
      DidCommError.DatabaseError(message: "Item n\u{3BF}t found"),
      .DatabaseError(message: "notfound"),
      .DatabaseError(message: "not  found"),
      .DatabaseError(message: "not foun"),
    ])
  func notFoundBoundary(failure: DidCommError) async {
    navia.setBehaviour("get") { _ in throw failure }

    let result = await repository.getSecureData(
      category: NaviaFixture.category, key: NaviaFixture.key)

    #expect(appError(result)?.message == "Navia database error: DatabaseError")
  }

  @Test("only getSecureData reads not found as nil; the other operations map it")
  func notFoundElsewhere() async {
    for operation in Self.operations where operation.name != "getSecureData" {
      navia.setBehaviour(operation.method) { _ in
        throw DidCommError.DatabaseError(message: "Item not found")
      }

      let error = await operation.call(repository)

      #expect(error?.message == "Navia database error: DatabaseError", "\(operation.name)")
      navia.setBehaviour(operation.method, nil)
    }
  }

  @Test("a rebind the ratchet layer cannot take comes back as an error naming the type only")
  func rebindWithoutTheRatchetIsAnError() async {
    // The manager of this suite has no ratchet layer, so the move cannot run
    let result = await repository.rebindRatchetPeer(
      ourDid: NaviaFixture.ownDID, oldPeerDid: NaviaFixture.peerDID, newPeerDid: "did:peer:2.EzNew",
      bundle: PeerBundle(
        ik: Data(repeating: 1, count: 32), otk: Data(repeating: 2, count: 32),
        kem: Data(repeating: 3, count: 1184), caps: 0),
      alongside: {})

    let error = appError(result)
    #expect(error?.kind == .generalError)
    #expect(error?.message == "Failed to move a ratchet session: RatchetLayerMissingError")
    #expect(error?.cause == nil)
  }

  @Test("a bundle the engine refuses is a validation error, any other failure is by type")
  func ratchetFailures() async {
    let bundle = PeerBundle(
      ik: Data(repeating: 1, count: 32), otk: Data(repeating: 2, count: 32),
      kem: Data(repeating: 3, count: 1184), caps: 0)
    func repository(_ name: String, _ ratchet: FakeRatchet) -> NaviaRepositoryImpl {
      NaviaRepositoryImpl(
        naviaManager: NaviaManager(
          keyGate: keyGate, mediatorOrigin: NaviaFixture.mediatorOrigin,
          storage: NaviaStorage(directory: folder.url.appending(path: name)), ratchet: ratchet,
          makeInterface: navia.factory, queue: navia.queue, log: RecordingLogSink().log(.navia)))
    }
    func rebind(_ failure: any Error) async -> AppError? {
      let ratchet = FakeRatchet()
      ratchet.failRebind(with: failure)
      return appError(
        await repository("rebind", ratchet).rebindRatchetPeer(
          ourDid: NaviaFixture.ownDID, oldPeerDid: NaviaFixture.peerDID,
          newPeerDid: "did:peer:2.EzNew", bundle: bundle, alongside: {}))
    }
    func start(_ failure: any Error) async -> AppError? {
      let ratchet = FakeRatchet()
      ratchet.failStart(with: failure)
      return appError(
        await repository("start", ratchet).startRatchetSession(
          ourDid: NaviaFixture.ownDID, peerDid: NaviaFixture.peerDID, bundle: bundle))
    }

    for refusal in [RatchetCryptoError(.nonContributoryKey), RatchetCryptoError(.malformed)] {
      #expect(await rebind(refusal)?.kind == .validationError)
      #expect(await start(refusal)?.kind == .validationError)
    }
    let badPickle = RatchetCryptoError(.badPickle)
    #expect(await rebind(badPickle)?.message == "Failed to move a ratchet session: bad_pickle")
    #expect(await start(badPickle)?.message == "Failed to start a ratchet session: bad_pickle")
    #expect(await rebind(CancellationError())?.cause is CancellationError)
    #expect(await start(CancellationError())?.cause is CancellationError)
    // A busy or full database is kept as its refusal, so the frame is not counted against
    #expect(await rebind(DatabaseBusyError())?.cause is DatabaseBusyError)
    #expect(await start(StorageUnavailableError())?.cause is StorageUnavailableError)
  }

  @Test("a rebind whose caller's writes throw comes back as an error naming the type only")
  func rebindAlongsideFailure() async {
    struct WriteFailed: Error {}
    let repository = NaviaRepositoryImpl(
      naviaManager: NaviaManager(
        keyGate: keyGate, mediatorOrigin: NaviaFixture.mediatorOrigin,
        storage: NaviaStorage(directory: folder.url.appending(path: "rebind-alongside")),
        ratchet: FakeRatchet(), makeInterface: navia.factory, queue: navia.queue,
        log: RecordingLogSink().log(.navia)))

    let result = await repository.rebindRatchetPeer(
      ourDid: NaviaFixture.ownDID, oldPeerDid: NaviaFixture.peerDID, newPeerDid: "did:peer:2.EzNew",
      bundle: PeerBundle(
        ik: Data(repeating: 1, count: 32), otk: Data(repeating: 2, count: 32),
        kem: Data(repeating: 3, count: 1184), caps: 0),
      alongside: { throw WriteFailed() })

    let error = appError(result)
    #expect(error?.kind == .generalError)
    #expect(error?.message == "Failed to move a ratchet session: WriteFailed")
    #expect(error?.cause == nil)
  }

  @Test("a not-found read still answers null")
  func notFoundStillAnswersNull() async {
    navia.setBehaviour("get") { _ in
      throw DidCommError.DatabaseError(
        message: "Database error: Item not found for \(NaviaFixture.peerDID)")
    }

    let result = await repository.getSecureData(
      category: NaviaFixture.category, key: NaviaFixture.key)

    guard case .success(let value) = result else {
      Issue.record("expected a success, got an error")
      return
    }
    #expect(value == nil)
  }

  @Test("the operations hand the manager's results through")
  func successes() async throws {
    try await manager.initialize()
    navia.clearCalls()

    let did = await repository.generateDID(
      serviceEndpoint: NaviaFixture.serviceEndpoint, routingKeys: [NaviaFixture.routingKey])
    let packed = await repository.packRouted(
      NaviaFixture.plaintext, senderDID: NaviaFixture.ownDID, recipientDID: NaviaFixture.peerDID)
    let stored = await repository.storeSecureData(
      category: NaviaFixture.category, key: NaviaFixture.key, value: NaviaFixture.storedValue)
    let value = await repository.getSecureData(
      category: NaviaFixture.category, key: NaviaFixture.key)
    let updated = await repository.updateSecureData(
      category: NaviaFixture.category, key: NaviaFixture.key, value: NaviaFixture.storedValue)
    let removed = await repository.removeSecureData(
      category: NaviaFixture.category, key: NaviaFixture.key)

    #expect(did.value == NaviaFixture.generatedDID)
    #expect(packed.value == RoutedFrame(frame: NaviaFixture.packed, ackId: NaviaFixture.ackId))
    #expect(stored.value != nil)
    #expect(value.value == NaviaFixture.storedValue)
    #expect(updated.value != nil)
    #expect(removed.value != nil)
    #expect(
      navia.callNames == ["generateDid", "packRouted", "insert", "get", "update", "remove"])
  }

  @Test("initialize, isInitialized and close hand straight to the manager")
  func lifecycle() async throws {
    #expect(await repository.isInitialized() == false)

    try await repository.initialize()
    #expect(await repository.isInitialized())
    #expect(await manager.isInitialized())

    await repository.close()
    #expect(await repository.isInitialized() == false)
  }

  @Test("initialize passes the manager's error through unchanged")
  func initializeFailure() async {
    keyGate.close()

    let thrown = await failureOf { try await repository.initialize() }

    #expect(thrown as? KeyGateClosedError == KeyGateClosedError(site: .naviaOpen))
  }
}

/// An error with a text of its own, which Kotlin's `IllegalStateException` has.
private struct IllegalStateException: Error, CustomStringConvertible {
  let description: String

  init(_ message: String) {
    description = message
  }
}
