import NyxDomain
import NyxL10n
import NyxProtocol

/// The fields of a scanned invite QR code.
public struct ScannedQrData: Sendable, Hashable {
  /// The inviter's DID.
  public var did: String
  /// The invite's nonce, which the INVITE echoes back.
  public var nonce: String
  /// The inviter's display name.
  public var name: String
  /// The `rk` of the code: the inviter's keys to start the Olm session from, with the fingerprint
  /// of its ML-KEM key.
  public var keys: InviteKeys
  /// How the code reached this device.
  public var intake: ScanIntake

  public init(did: String, nonce: String, name: String, keys: InviteKeys, intake: ScanIntake) {
    self.did = did
    self.nonce = nonce
    self.name = name
    self.keys = keys
    self.intake = intake
  }
}

/// What went wrong on the Scan code tab: nyx-android's `QrScanError`. It carries no text: the tab
/// maps each case to a string, and nothing scanned or returned by a lower layer (DIDs, the
/// payload, an error's message) can reach the UI through it. The raw value is the Kotlin name.
public enum QrScanError: String, Sendable, Hashable, CaseIterable {
  /// The device has no camera; codes can still be entered by hand.
  case noCamera = "NO_CAMERA"
  /// The camera hardware check itself failed; treated as no camera.
  case cameraCheckFailed = "CAMERA_CHECK_FAILED"
  /// The camera permission state could not be read.
  case permissionCheckFailed = "PERMISSION_CHECK_FAILED"
  /// The scanner reported an error for a frame.
  case scanFailed = "SCAN_FAILED"
  /// Scanning could not be started.
  case startFailed = "START_FAILED"
  /// The scanned code is not a connection code.
  case invalidFormat = "INVALID_FORMAT"
  /// The scanned code could not be validated.
  case validationFailed = "VALIDATION_FAILED"
  /// The code passed validation but its payload did not parse.
  case parseFailed = "PARSE_FAILED"
  /// No server DID is on file, or it could not be read.
  case serverDidUnavailable = "SERVER_DID_UNAVAILABLE"
  /// The pairwise DID for the contact could not be generated.
  case didGenerationFailed = "DID_GENERATION_FAILED"
  /// DID generation answered with a state it never should.
  case unexpectedState = "UNEXPECTED_STATE"
  /// The phone has no network, so nothing can be sent.
  case noInternet = "NO_INTERNET"
  /// The phone has a network and Nyx did not connect to the mediator over it.
  case noConnection = "NO_CONNECTION"
  /// The AUTH message could not be sent.
  case authSendFailed = "AUTH_SEND_FAILED"
  /// No user profile is stored, or it could not be read.
  case noProfile = "NO_PROFILE"
  /// The PENDING conversation could not be created.
  case conversationCreateFailed = "CONVERSATION_CREATE_FAILED"
  /// The INVITE could not be sent.
  case invitationSendFailed = "INVITATION_SEND_FAILED"
  /// The invite link was no longer waiting when Add was tapped.
  case linkInvalid = "LINK_INVALID"
  /// The mediator holds no key for the code (it expired, or the mediator cannot serve one) or a
  /// key that is not the code's: the code is no longer valid.
  case codeNoLongerValid = "CODE_NO_LONGER_VALID"
  /// A linked device's scan waits for the main device, which did not answer in time.
  case mainDeviceAway = "MAIN_DEVICE_AWAY"
  /// The main device has a chat with the code's owner already.
  case alreadyContact = "ALREADY_CONTACT"
  /// A linked device at Maximum: the main device takes a code only when the person scans it there.
  case mainOnly = "MAIN_ONLY"
}

extension QrScanError {
  /// The line the tab shows for the error: every case has its own copy or shares one with the
  /// errors that read the same to a person. The switch has no default, so a new case fails to
  /// compile until it has a message.
  public var messageKey: L10nKey {
    switch self {
    case .noCamera, .cameraCheckFailed: .errorCameraUnavailable
    case .permissionCheckFailed, .startFailed: .errorCameraInitFailed
    case .scanFailed: .errorCameraDetectionFailed
    case .invalidFormat: .qrScanErrorInvalidCode
    case .validationFailed: .qrScanErrorValidationFailed
    case .parseFailed: .qrScanErrorParseFailed
    case .serverDidUnavailable, .didGenerationFailed, .unexpectedState, .authSendFailed:
      .qrScanErrorSetupFailed
    case .noInternet: .errorNoInternet
    case .noConnection: .errorNeedsConnection
    case .noProfile: .qrGenerateErrorNoProfile
    case .conversationCreateFailed: .qrScanErrorChatCreateFailed
    case .invitationSendFailed: .qrScanErrorInviteSendFailed
    case .linkInvalid: .inviteLinkInvalid
    case .codeNoLongerValid: .inviteErrorNoLongerValid
    case .mainDeviceAway: .wordCodeErrorMainDevice
    case .alreadyContact: .qrScanErrorAlreadyContact
    case .mainOnly: .maximumFromMainDevice
    }
  }
}

/// Why a typed one-time code was not sent, or sent and refused. The text of the code never travels
/// with it.
public enum CodeEntryProblem: Sendable, Hashable {
  /// The word at `position`, counted from 1, is not one of the list.
  case unknownWord(position: Int)
  /// The words read but their check does not hold: one is wrong or out of place.
  case checksum
  /// Not eight words and not 18 letters.
  case length
  /// The code is not valid or was already used.
  case invalid
  /// Too many tries; `retryAfterSeconds`, when the mediator said.
  case rateLimited(retryAfterSeconds: Int64?)
  case noInternet
  /// The phone has a network and Nyx did not connect to the mediator over it.
  case noConnection
  /// The mediator could not be reached or something on this device failed; nothing says the code
  /// is bad.
  case failed
  /// A linked device's request waits for the main device, which did not answer in time.
  case mainDeviceAway
  /// A linked device at Maximum: the code is entered on the main device.
  case mainOnly
}

/// The state of the code entry sheet.
public struct CodeEntryState: Sendable, Hashable {
  public var isSending: Bool
  /// The send waits for the connection: it can still be cancelled.
  public var isConnecting: Bool
  public var problem: CodeEntryProblem?
  /// The request went out: the sheet says so and closes.
  public var sent: Bool

  public init(
    isSending: Bool = false, isConnecting: Bool = false, problem: CodeEntryProblem? = nil,
    sent: Bool = false
  ) {
    self.isSending = isSending
    self.isConnecting = isConnecting
    self.problem = problem
    self.sent = sent
  }
}

/// An invite link waiting for "Add <name>?": the inviter's name as the code carries it, cleaned
/// for display (`DisplayNameSanitizer`). The name stays out of any log: nyx-android's
/// `LinkConfirm`.
public struct LinkConfirm: Sendable, Hashable, CustomStringConvertible, CustomDebugStringConvertible
{
  public var name: String

  public init(name: String) {
    self.name = name
  }

  public var description: String { "LinkConfirm" }
  public var debugDescription: String { "LinkConfirm" }
}

/// What the Scan code tab shows.
public struct QrScanUiState: Sendable, Hashable {
  /// The wait between two scans that are taken, in milliseconds.
  public static let defaultScanCooldownMs: Int64 = 3_000

  public var isLoading: Bool
  /// True until the hardware check says otherwise.
  public var hasCameraHardware: Bool
  public var cameraPermissionState: CameraPermissionState
  public var isScanning: Bool
  public var scannedCode: String
  public var isValidCode: Bool
  public var error: QrScanError?
  public var isProcessingCode: Bool
  /// True once the user has tapped "Allow Camera": the camera preview shows and asks the system.
  public var hasRequestedPermission: Bool
  public var scannedQrData: ScannedQrData?
  /// My pairwise DID for the scanned contact, once generated.
  public var myDidForContact: String?
  public var isSendingAuth: Bool
  public var isSendingInvite: Bool
  /// True while the code's device is asked whether the scanned code is a contact's already.
  public var isCheckingContact: Bool
  /// True once the INVITE has gone out.
  public var connectionFlowComplete: Bool
  public var pendingInvitation: ConnectionInvitation?
  /// When the last scan was taken, in milliseconds since 1970.
  public var lastScannedTime: Int64
  public var scanCooldownMs: Int64
  /// True while the invite modal is to be shown, for `scannedContactName`.
  public var showInviteModal: Bool
  public var scannedContactName: String
  public var isWebSocketConnected: Bool
  /// The sheet where a one-time word code is entered.
  public var codeEntry: CodeEntryState
  /// True while a scan's flow waits for the connection.
  public var isConnecting: Bool

  public init(
    isLoading: Bool = false,
    hasCameraHardware: Bool = true,
    cameraPermissionState: CameraPermissionState = .notRequested,
    isScanning: Bool = false,
    scannedCode: String = "",
    isValidCode: Bool = false,
    error: QrScanError? = nil,
    isProcessingCode: Bool = false,
    hasRequestedPermission: Bool = false,
    scannedQrData: ScannedQrData? = nil,
    myDidForContact: String? = nil,
    isSendingAuth: Bool = false,
    isSendingInvite: Bool = false,
    isCheckingContact: Bool = false,
    connectionFlowComplete: Bool = false,
    pendingInvitation: ConnectionInvitation? = nil,
    lastScannedTime: Int64 = 0,
    scanCooldownMs: Int64 = Self.defaultScanCooldownMs,
    showInviteModal: Bool = false,
    scannedContactName: String = "",
    isWebSocketConnected: Bool = false,
    codeEntry: CodeEntryState = CodeEntryState(),
    isConnecting: Bool = false
  ) {
    self.isLoading = isLoading
    self.hasCameraHardware = hasCameraHardware
    self.cameraPermissionState = cameraPermissionState
    self.isScanning = isScanning
    self.scannedCode = scannedCode
    self.isValidCode = isValidCode
    self.error = error
    self.isProcessingCode = isProcessingCode
    self.hasRequestedPermission = hasRequestedPermission
    self.scannedQrData = scannedQrData
    self.myDidForContact = myDidForContact
    self.isSendingAuth = isSendingAuth
    self.isSendingInvite = isSendingInvite
    self.isCheckingContact = isCheckingContact
    self.connectionFlowComplete = connectionFlowComplete
    self.pendingInvitation = pendingInvitation
    self.lastScannedTime = lastScannedTime
    self.scanCooldownMs = scanCooldownMs
    self.showInviteModal = showInviteModal
    self.scannedContactName = scannedContactName
    self.isWebSocketConnected = isWebSocketConnected
    self.codeEntry = codeEntry
    self.isConnecting = isConnecting
  }

  /// Whether the "Camera access needed" prompt shows: a camera, no tap on "Allow Camera" yet, and
  /// the permission not requested or denied.
  public var shouldRequestCameraPermission: Bool {
    hasCameraHardware && !hasRequestedPermission
      && (cameraPermissionState == .notRequested || cameraPermissionState == .denied)
  }

  /// Whether the camera preview shows, which asks the system for the camera when it is not
  /// allowed yet: a camera, and a tap on "Allow Camera" or the permission granted.
  public var shouldShowCameraPreview: Bool {
    hasCameraHardware && (hasRequestedPermission || cameraPermissionState == .granted)
  }

  /// Whether the permission denied message shows.
  public var shouldShowPermissionDenied: Bool {
    hasCameraHardware && cameraPermissionState == .permanentlyDenied
  }

  /// Whether the device has no camera.
  public var shouldShowNoCameraMessage: Bool {
    !hasCameraHardware
  }
}
