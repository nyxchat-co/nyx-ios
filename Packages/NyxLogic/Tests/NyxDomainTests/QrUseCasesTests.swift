import Foundation
import NyxFoundation
import NyxLogicTestSupport
import NyxProtocol
import Testing

@testable import NyxDomain

/// `CheckCameraHardwareUseCase`: nyx-android's `CheckCameraHardwareUseCaseTest`, case for case.
@Suite(.timeLimit(.minutes(1)))
struct CheckCameraHardwareUseCaseTests {
  private let qrScanRepository = FakeQrScanRepository()

  private var useCase: CheckCameraHardwareUseCase {
    CheckCameraHardwareUseCase(qrScanRepository: qrScanRepository)
  }

  @Test("should report whether the device has camera hardware", arguments: [true, false])
  func hardware(has: Bool) async throws {
    qrScanRepository.stub { $0.hasCameraHardware = { has } }

    let result = try await useCase(())

    #expect(result == .success(hasCameraHardware: has))
  }

  @Test("invoke returns Error when repository throws exception")
  func repositoryThrows() async throws {
    qrScanRepository.stub { $0.hasCameraHardware = { throw TestFailure("Hardware check failed") } }

    let result = try await useCase(())

    #expect(result == .error(.hardwareCheckFailed))
  }

  @Test("a cancelled check is thrown on, not an error result")
  func cancellation() async {
    qrScanRepository.stub { $0.hasCameraHardware = { throw CancellationError() } }

    await #expect(throws: CancellationError.self) { try await useCase(()) }
  }
}

/// `GetCameraPermissionStateUseCase`: nyx-android's `GetCameraPermissionStateUseCaseTest`, case for
/// case.
@Suite(.timeLimit(.minutes(1)))
struct GetCameraPermissionStateUseCaseTests {
  private let qrScanRepository = FakeQrScanRepository()

  private var useCase: GetCameraPermissionStateUseCase {
    GetCameraPermissionStateUseCase(qrScanRepository: qrScanRepository)
  }

  private func given(_ state: CameraPermissionState) {
    qrScanRepository.stub { $0.getCameraPermissionState = { state } }
  }

  @Test(
    "should return the permission state the repository holds",
    arguments: [
      CameraPermissionState.granted, .notRequested, .denied, .permanentlyDenied,
    ])
  func permissionState(state: CameraPermissionState) async throws {
    given(state)

    let result = try await useCase(())

    #expect(result == .success(permissionState: state))
    #expect(qrScanRepository.calls == [.getCameraPermissionState])
  }

  @Test("execute returns error when repository throws exception")
  func repositoryThrows() async throws {
    qrScanRepository.stub {
      $0.getCameraPermissionState = { throw TestFailure("Permission check failed") }
    }

    let result = try await useCase(())

    #expect(result == .error(.permissionCheckFailed))
    #expect(qrScanRepository.calls == [.getCameraPermissionState])
  }

  @Test("a cancelled check is thrown on, not an error result")
  func cancellation() async {
    qrScanRepository.stub { $0.getCameraPermissionState = { throw CancellationError() } }

    await #expect(throws: CancellationError.self) { try await useCase(()) }
  }
}

/// `ValidateConnectionCodeUseCase`: nyx-android's `ValidateConnectionCodeUseCaseTest`, case for
/// case but one. `execute returns error when repository throws exception` is not ported: the
/// repository's `validateConnectionCode(_:)` cannot throw on iOS, so `unknownError` comes only from
/// a loading result, which a case of its own checks.
@Suite(.timeLimit(.minutes(1)))
struct ValidateConnectionCodeUseCaseTests {
  private let qrScanRepository = FakeQrScanRepository()

  private var useCase: ValidateConnectionCodeUseCase {
    ValidateConnectionCodeUseCase(qrScanRepository: qrScanRepository)
  }

  private func given(_ result: AppResult<Bool>) {
    qrScanRepository.stub { $0.validateConnectionCode = { _ in result } }
  }

  @Test("execute returns success when code is valid")
  func valid() async throws {
    given(.success(true))

    let result = try await useCase("valid_connection_code_12345")

    #expect(result == .success(isValid: true))
    #expect(qrScanRepository.calls == [.validateConnectionCode("valid_connection_code_12345")])
  }

  @Test(
    "execute returns success when the repository says the code is invalid, empty or blank ones too",
    arguments: ["invalid", "", "   "])
  func invalid(code: String) async throws {
    given(.success(false))

    let result = try await useCase(code)

    #expect(result == .success(isValid: false))
    #expect(qrScanRepository.calls == [.validateConnectionCode(code)])
  }

  @Test("execute returns error when repository returns error")
  func repositoryError() async throws {
    given(.error(.networkError(message: "Validation failed")))

    let result = try await useCase("test_code")

    #expect(result == .error(.validationFailed))
    #expect(qrScanRepository.calls == [.validateConnectionCode("test_code")])
  }

  @Test("a loading result is an unknown error")
  func loading() async throws {
    given(.loading)

    let result = try await useCase("test_code")

    #expect(result == .error(.unknownError))
  }

  @Test("a validation the repository reports as cancelled is thrown on, not an error result")
  func cancellation() async {
    given(.error(.unknownError(message: "cancelled", cause: CancellationError())))

    await #expect(throws: CancellationError.self) { try await useCase("test_code") }
  }
}

/// The scanning use cases Android has no tests for: `RequestCameraPermissionUseCase`,
/// `StartQrScanningUseCase` and `StopQrScanningUseCase`.
@Suite(.timeLimit(.minutes(1)))
struct QrScanningUseCasesTests {
  private let qrScanRepository = FakeQrScanRepository()

  @Test("the permission request reads the state the screen's request left")
  func requestPermission() async throws {
    qrScanRepository.stub { $0.requestCameraPermission = { .denied } }

    let result = try await RequestCameraPermissionUseCase(qrScanRepository: qrScanRepository)(())

    #expect(result == .success(permissionState: .denied))
    #expect(qrScanRepository.calls == [.requestCameraPermission])
  }

  @Test("a failed permission request is an error result")
  func requestPermissionFails() async throws {
    qrScanRepository.stub { $0.requestCameraPermission = { throw TestFailure("refused") } }

    let result = try await RequestCameraPermissionUseCase(qrScanRepository: qrScanRepository)(())

    #expect(result == .error(.permissionRequestFailed))
  }

  @Test("starting hands on the repository's stream, which says scanning has started")
  func start() async throws {
    let result = try await StartQrScanningUseCase(qrScanRepository: qrScanRepository)(())

    guard case .success(let scanResults) = result else {
      Issue.record("Expected success but was \(result)")
      return
    }
    var iterator = scanResults.makeAsyncIterator()
    let first = await iterator.next()
    guard case .loading = first else {
      Issue.record("Expected the stream to start with loading")
      return
    }
    #expect(qrScanRepository.calls == [.startScanning])
  }

  @Test("stopping succeeds, and a failed stop is an error result")
  func stop() async throws {
    let useCase = StopQrScanningUseCase(qrScanRepository: qrScanRepository)
    #expect(try await useCase(()) == .success)

    qrScanRepository.stub { $0.stopScanning = { throw TestFailure("busy") } }
    #expect(try await useCase(()) == .error(.stopScanningFailed))
    #expect(qrScanRepository.calls == [.stopScanning, .stopScanning])
  }

  @Test("a cancelled stop is thrown on, not an error result")
  func stopCancelled() async {
    qrScanRepository.stub { $0.stopScanning = { throw CancellationError() } }

    await #expect(throws: CancellationError.self) {
      try await StopQrScanningUseCase(qrScanRepository: qrScanRepository)(())
    }
  }
}

/// `InviteQrPayload`, the QR screens' reader of an invite payload, with org.json's texts.
struct InviteQrPayloadTests {
  private static let payload =
    #"{"did":"did:peer:2.EzScannedContact","nonce":"9f86d081884c7d659a2feaa0c55ad015","name":"Bojana"}"#

  @Test("reads each field of an invite payload")
  func readsFields() throws {
    let payload = try InviteQrPayload(parsing: Self.payload)

    #expect(try payload.getString("did") == "did:peer:2.EzScannedContact")
    #expect(try payload.getString("nonce") == "9f86d081884c7d659a2feaa0c55ad015")
    #expect(try payload.getString("name") == "Bojana")
    #expect(payload.optString("did") == "did:peer:2.EzScannedContact")
  }

  @Test("reads the keys of the code, and refuses an rk that is not {ik, otk, caps, kh}")
  func readsKeys() throws {
    let keys = FakeNaviaRepository.testBundle.inviteKeys()
    let text = #"{"did":"did:peer:2.Ez","rk":\#(keys.encoded().compactText)}"#

    #expect(try InviteQrPayload(parsing: text).getKeys() == keys)
    for refused in [
      #"{"did":"did:peer:2.Ez"}"#,
      #"{"rk":\#(FakeNaviaRepository.testBundle.encoded().compactText)}"#,
      text.replacingOccurrences(
        of: #""caps":\#(keys.caps)"#, with: #""caps":0x10"#),
    ] {
      let payload = try InviteQrPayload(parsing: refused)
      #expect(throws: InviteQrPayloadError.badBundle) { try payload.getKeys() }
    }
  }

  @Test("a missing field is org.json's No value error, and its fallback for optString")
  func missingField() throws {
    let payload = try InviteQrPayload(parsing: #"{"did":"did:peer:2.Ez"}"#)

    #expect(payload.optString("nonce") == "")
    #expect(payload.optString("nonce", fallback: "none") == "none")
    do {
      _ = try payload.getString("nonce")
      Issue.record("Expected an error")
    } catch {
      #expect(throwableMessage(error) == "No value for nonce")
    }
  }

  @Test("text that is not an object is refused with org.json's message")
  func notAnObject() {
    do {
      _ = try InviteQrPayload(parsing: "[1]")
      Issue.record("Expected an error")
    } catch {
      #expect(throwableMessage(error) == "Value is not a JSONObject")
    }
  }
}

/// `QrErrorProviderImpl`: the order of the messages and the 64 that wait for a reader. nyx-android
/// has no test of its own for `QrErrorProviderImpl`.
struct QrErrorProviderImplTests {
  @Test("hands each message on in order, keeping the first 64 that wait and dropping the rest")
  func buffersInOrder() async {
    let provider = QrErrorProviderImpl()
    for index in 0..<(QrErrorProviderImpl.capacity + 1) {
      provider.showQrError(.resource(.inviteErrorQrGenerationFailed, formatArgs: [index]))
    }

    var received: [BannerMessage] = []
    for await message in provider.qrErrors {
      received.append(message)
      if received.count == QrErrorProviderImpl.capacity { break }
    }

    #expect(
      received
        == (0..<QrErrorProviderImpl.capacity).map {
          .resource(.inviteErrorQrGenerationFailed, formatArgs: [$0])
        })
  }
}

/// `GenerateInviteQrCodeWithRetryUseCase` called as a `UseCase`, as the QR code screen calls it.
@Suite(.timeLimit(.minutes(1)))
struct GenerateInviteQrCodeUseCaseConformanceTests {
  @Test("calling it with the contact's name generates the code for that name")
  func callsWithContactName() async throws {
    let inviteRepository = FakeInviteRepository()
    inviteRepository.stub { $0.generateInviteLink = { _ in .success("payload") } }
    let useCase: any UseCase<String, GenerateInviteQrCodeWithRetryUseCase.Result> =
      GenerateInviteQrCodeWithRetryUseCase(
        inviteRepository: inviteRepository, qrCodeRenderer: FakeQrCodeRenderer(),
        requireConnection: RequireConnectionUseCase(
          webSocketRepository: FakeWebSocketRepository(connected: true)))

    let result = try await useCase("Alice")

    guard case .success(_, let qrData) = result else {
      Issue.record("Expected success but was \(result)")
      return
    }
    #expect(qrData == "payload")
    #expect(inviteRepository.calls == [.generateInviteLink(contactName: "Alice")])
  }
}
