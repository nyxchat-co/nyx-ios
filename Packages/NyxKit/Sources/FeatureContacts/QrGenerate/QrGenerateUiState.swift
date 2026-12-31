import CoreGraphics
import Foundation

/// What the Generate code tab shows.
public struct QrGenerateUiState: Sendable, Hashable, CustomStringConvertible,
  CustomDebugStringConvertible
{
  public var isLoading: Bool
  public var isGeneratingDid: Bool
  public var isGeneratingQrCode: Bool
  /// The DID the QR code carries, or empty before one is made.
  public var generatedDid: String
  /// The QR code.
  public var qrCodeImage: CGImage?
  /// `generatedDid` shortened for display.
  public var displayDid: String
  public var showSuccessMessage: Bool
  public var isWebSocketConnected: Bool
  /// The invite's QR payload, kept for the link. Never logged.
  public var qrData: String
  /// The invite link to hand to the share sheet, once. Set only after the code was marked as
  /// exported, and for the code that was marked, whatever the screen shows by then.
  public var linkToShare: String?
  /// The code is being marked as exported before it leaves: a second tap on a share button waits.
  public var isPreparingShare: Bool
  /// The code is made with the maximum anonymity mode on: its private mailbox is being prepared.
  public var isPreparingMailbox: Bool
  /// The eight words of the one-time code beside the QR code, empty while none is made. Never
  /// logged.
  public var wordCode: [String]
  /// The nonce of the invite behind `wordCode`, kept to revoke it when the codes are refreshed.
  public var codeNonce: String?
  public var isGeneratingCode: Bool
  /// The one-time code could not be made; the refresh button tries again.
  public var codeFailed: Bool
  /// The account holds as many live codes as the mediator allows and none can be revoked: the line
  /// says to try later, and nothing spins.
  public var codeLimited: Bool
  /// The generation waits for the connection.
  public var isConnecting: Bool

  public init(
    isLoading: Bool = false,
    isGeneratingDid: Bool = false,
    isGeneratingQrCode: Bool = false,
    generatedDid: String = "",
    qrCodeImage: CGImage? = nil,
    displayDid: String = "",
    showSuccessMessage: Bool = false,
    isWebSocketConnected: Bool = false,
    qrData: String = "",
    linkToShare: String? = nil,
    isPreparingShare: Bool = false,
    isPreparingMailbox: Bool = false,
    wordCode: [String] = [],
    codeNonce: String? = nil,
    isGeneratingCode: Bool = false,
    codeFailed: Bool = false,
    codeLimited: Bool = false,
    isConnecting: Bool = false
  ) {
    self.isLoading = isLoading
    self.isGeneratingDid = isGeneratingDid
    self.isGeneratingQrCode = isGeneratingQrCode
    self.generatedDid = generatedDid
    self.qrCodeImage = qrCodeImage
    self.displayDid = displayDid
    self.showSuccessMessage = showSuccessMessage
    self.isWebSocketConnected = isWebSocketConnected
    self.qrData = qrData
    self.linkToShare = linkToShare
    self.isPreparingShare = isPreparingShare
    self.isPreparingMailbox = isPreparingMailbox
    self.wordCode = wordCode
    self.codeNonce = codeNonce
    self.isGeneratingCode = isGeneratingCode
    self.codeFailed = codeFailed
    self.codeLimited = codeLimited
    self.isConnecting = isConnecting
  }

  /// Whether the QR code shows: a DID was made, its image is there, and nothing is loading.
  public var shouldShowQrCode: Bool {
    !generatedDid.isEmpty && qrCodeImage != nil && !isLoading
  }

  /// Whether the spinner shows.
  public var shouldShowLoading: Bool {
    isLoading || isGeneratingDid || isGeneratingQrCode
  }

  /// Whether the error shows: no DID and nothing loading.
  public var shouldShowError: Bool {
    generatedDid.isEmpty && !shouldShowLoading
  }
}

extension QrGenerateUiState {
  /// The payload, the link and the image stay out of any log.
  public var description: String { "QrGenerateUiState" }
  public var debugDescription: String { "QrGenerateUiState" }
}
