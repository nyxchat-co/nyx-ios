import NyxFoundation
import NyxProtocol

/// What the scanner does for contact verification before its INVITE goes out: keeps how the code
/// was read and the code's nonce on the PENDING row. A code that came as a link or an image may
/// have been seen by anyone, so only a camera scan can verify a chat. Verification is a bonus on the
/// pairing, never a condition of it: a failure here leaves the scan unverifiable and the INVITE goes
/// out as it would have.
public struct PrepareScanVerificationUseCase: Sendable {
  private let verification: any ContactVerificationRepository
  private let log: NyxLog

  public init(verification: any ContactVerificationRepository) {
    self.init(verification: verification, log: NyxLog(.contacts))
  }

  init(verification: any ContactVerificationRepository, log: NyxLog) {
    self.verification = verification
    self.log = log
  }

  /// - Parameters:
  ///   - conversationId: the scan's PENDING row.
  ///   - intake: how the code was read.
  ///   - nonce: the code's nonce.
  /// - Throws: `CancellationError` only.
  public func callAsFunction(conversationId: String, intake: ScanIntake, nonce: String)
    async throws
  {
    do {
      _ = try await verification.recordScan(
        conversationId: conversationId, intake: intake, nonce: nonce)
    } catch let cancellation as CancellationError {
      throw cancellation
    } catch {
      log.warning("The scan could not be prepared for verification: \(errorTypeName(error))")
    }
  }
}

/// Records that an invite code is about to leave the screen it is shown on, before it does: the
/// link shared or copied, or its image shared: nyx-android's `MarkInviteExportedUseCase`. Each way
/// out of the screen goes through this first, and goes on only when it says yes, because a code
/// that is marked here is never taken for one that only a device in front of the screen could hold.
public struct MarkInviteExportedUseCase: Sendable {
  private let inviteRepository: any InviteRepository

  public init(inviteRepository: any InviteRepository) {
    self.inviteRepository = inviteRepository
  }

  /// - Parameter qrData: the code's payload, the string its QR image holds.
  /// - Returns: whether the code may leave: false when its record could not be written, or the
  ///   payload names no nonce.
  public func callAsFunction(_ qrData: String) async -> Bool {
    guard let nonce = (try? JSONObject(parsing: qrData))?.optString("nonce", fallback: ""),
      !nonce.isBlank
    else { return false }
    return await inviteRepository.markExported(nonce: nonce)
  }
}
