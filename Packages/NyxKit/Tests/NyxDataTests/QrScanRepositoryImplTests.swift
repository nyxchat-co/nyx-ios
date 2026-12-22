import AVFoundation
import NyxDomain
import NyxFoundation
import NyxProtocol
import NyxTestSupport
import Testing

@testable import NyxData

/// `QrScanRepositoryImpl`: the port of nyx-android's `QrScanRepositoryImplTest`, case by case, and
/// the camera permission and hardware reads Android leaves to the framework.
@Suite(.timeLimit(.minutes(1)))
struct QrScanRepositoryImplTests {
  private static let validDid = "did:peer:2.Ez6LSbysY2xFMRpGMhb7tFTLMpeuPRaqaWM8ecxnYuo1Ubg2M"
  private static let validNonce = "9f86d081884c7d659a2feaa0c55ad015"
  private static let validName = "Sara"

  // validateConnectionCode never reads the camera; the seams keep the test off the device's.
  private let repository = QrScanRepositoryImpl(
    authorizationStatus: { .notDetermined }, hasCamera: { false })

  private func payload(
    did: String? = validDid, nonce: String? = validNonce, name: String? = validName,
    rk: JSONObject? = testInviterBundle.inviteKeys().encoded()
  ) -> String {
    var json = JSONObject()
    if let did { json.put("did", did) }
    if let nonce { json.put("nonce", nonce) }
    if let name { json.put("name", name) }
    if let rk { json.put("rk", rk) }
    return json.serialized() ?? ""
  }

  private func validate(_ code: String, sourceLocation: SourceLocation = #_sourceLocation) async
    -> Bool
  {
    let result = await repository.validateConnectionCode(code)
    guard case .success(let valid) = result else {
      Issue.record("Validation should not error, was \(result)", sourceLocation: sourceLocation)
      return false
    }
    return valid
  }

  @Test("should reject a link code, which only the Linked devices scanner reads")
  func rejectsALinkCode() async {
    var json = JSONObject()
    json.put("v", Int64(1))
    json.put("kind", LinkCodec.kind)
    json.put("did", Self.validDid)
    json.put("nonce", Self.validNonce)
    json.put("name", Self.validName)
    json.put("rk", testInviterBundle.inviteKeys().encoded())

    #expect(await validate(json.serialized() ?? "") == false)
  }

  @Test("should reject a payload without the keys the Olm session starts from")
  func rejectsAPayloadWithoutKeys() async {
    #expect(await !validate(payload(rk: nil)))
  }

  @Test("should reject a payload whose keys are not two 32-byte keys")
  func rejectsMalformedKeys() async {
    var short = testInviterBundle.inviteKeys().encoded()
    short.put("ik", "AAAA")
    var noHash = testInviterBundle.inviteKeys().encoded()
    _ = noHash.remove("kh")
    // A whole bundle is not what a code carries: its ML-KEM key comes from the mediator
    #expect(await !validate(payload(rk: short)))
    #expect(await !validate(payload(rk: noHash)))
    #expect(await !validate(payload(rk: testInviterBundle.encoded())))
    #expect(await !validate(payload(rk: JSONObject())))
  }

  @Test("should accept a well formed connection payload")
  func acceptsAWellFormedPayload() async {
    #expect(await validate(payload()))
  }

  @Test("should reject an uppercase hex nonce")
  func rejectsAnUppercaseNonce() async {
    // Nonces are generated lower-case and the nonce is the literal storage key for the
    // pending-connection record, so an upper-case variant would validate here and then never
    // resolve to a record.
    #expect(!(await validate(payload(nonce: Self.validNonce.uppercased()))))
  }

  @Test("should reject a code that is not JSON")
  func rejectsACodeThatIsNotJson() async {
    // The old length-only rule accepted this
    #expect(!(await validate("some-long-scanned-string")))
  }

  @Test("should reject a blank code")
  func rejectsABlankCode() async {
    #expect(!(await validate("")))
  }

  @Test("should reject a DID that is not a peer DID, only its prefix, or missing")
  func rejectsAnInvalidDid() async {
    #expect(
      !(await validate(payload(did: "did:key:z6MkhaXgBZDvotDkL5257faiztiGiC2QtKLGpbnnEGta2doK"))))
    #expect(!(await validate(payload(did: "did:peer:"))))
    #expect(!(await validate(payload(did: nil))))
  }

  @Test("should reject a nonce that is not 32 hex characters")
  func rejectsANonceThatIsNot32Hex() async {
    #expect(!(await validate(payload(nonce: "9f86d081884c7d659a2feaa0c55ad01"))), "Too short")
    #expect(!(await validate(payload(nonce: Self.validNonce + "ab"))), "Too long")
    #expect(!(await validate(payload(nonce: "9f86d081884c7d659a2feaa0c55ad0zz"))), "Non-hex")
    #expect(!(await validate(payload(nonce: nil))), "Missing")
  }

  @Test("should accept a name at the QR name limit and reject a blank, missing or longer one")
  func checksTheName() async {
    #expect(await validate(payload(name: String(repeating: "n", count: 64))))
    #expect(!(await validate(payload(name: String(repeating: "n", count: 65)))))
    #expect(!(await validate(payload(name: "   "))))
    #expect(!(await validate(payload(name: nil))))
  }

  @Test("should reject a JSON payload with the right shape but wrong fields")
  func rejectsAPayloadWithWrongFields() async {
    var decoy = JSONObject()
    decoy.put("url", "https://example.com/join")
    decoy.put("token", "abcdefghijklmnop")

    #expect(!(await validate(decoy.serialized() ?? "")))
  }

  // MARK: - Beyond Android's cases

  @Test("counts the name in UTF-16 units, as Kotlin's length does")
  func countsTheNameInUtf16Units() async {
    // 32 emoji are 64 UTF-16 units, at the limit; one more is over it
    #expect(await validate(payload(name: String(repeating: "\u{1F642}", count: 32))))
    #expect(!(await validate(payload(name: String(repeating: "\u{1F642}", count: 33)))))
  }

  @Test(
    "maps the camera authorization the way Android's checkSelfPermission answers",
    arguments: [
      (AVAuthorizationStatus.authorized, CameraPermissionState.granted),
      (.notDetermined, .denied),
      (.denied, .denied),
      (.restricted, .denied),
    ])
  func mapsTheCameraAuthorization(status: AVAuthorizationStatus, expected: CameraPermissionState)
    async throws
  {
    let repository = QrScanRepositoryImpl(authorizationStatus: { status }, hasCamera: { true })

    #expect(try await repository.getCameraPermissionState() == expected)
    // The scanning screen makes the request; this reads the state it left
    #expect(try await repository.requestCameraPermission() == expected)
  }

  @Test("answers whether the device has a camera")
  func answersWhetherTheDeviceHasACamera() async throws {
    let withCamera = QrScanRepositoryImpl(authorizationStatus: { .authorized }, hasCamera: { true })
    let withoutCamera = QrScanRepositoryImpl(
      authorizationStatus: { .authorized }, hasCamera: { false })

    #expect(try await withCamera.hasCameraHardware())
    #expect(try await !withoutCamera.hasCameraHardware())
  }

  @Test("signals that scanning started, and stops without touching the camera")
  func signalsThatScanningStarted() async throws {
    var results = repository.startScanning().makeAsyncIterator()

    let first = await results.next()
    guard case .loading = first else {
      Issue.record("Expected loading first, was \(String(describing: first))")
      return
    }
    try await repository.stopScanning()
  }

  #if targetEnvironment(simulator)
    @Test("reads the simulator's camera through the shipping initializer")
    func readsTheSimulatorsCamera() async throws {
      let repository = QrScanRepositoryImpl()

      // The simulator has no camera; its permission reads as the system holds it
      let granted = AVCaptureDevice.authorizationStatus(for: .video) == .authorized
      #expect(try await !repository.hasCameraHardware())
      #expect(try await repository.getCameraPermissionState() == (granted ? .granted : .denied))
    }
  #endif
}
