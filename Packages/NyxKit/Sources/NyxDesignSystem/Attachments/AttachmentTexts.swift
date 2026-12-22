import Foundation
import NyxDomain
import NyxL10n
import NyxProtocol

/// The attachments protocol text of `status`; the preparing line names the kind:
/// nyx-android's `statusText`, as the key the view resolves.
public func attachmentStatusText(_ status: AttachmentStatus, kind: AttachmentKind) -> L10nKey {
  switch status {
  case .preparing:
    switch kind {
    case .image: .attachmentStatePreparingPhoto
    case .video: .attachmentStatePreparingVideo
    case .voice: .attachmentStatePreparingVoice
    case .file: .attachmentStatePreparingFile
    }
  case .waitingToSend: .attachmentStateWaitingToSend
  case .sending: .attachmentStateSending
  case .downloading: .attachmentStateDownloading
  case .expired: .attachmentStateExpired
  case .unavailable: .attachmentStateUnavailable
  case .expiredBeforeSending: .attachmentStateExpiredBeforeSending
  case .corrupt: .attachmentStateCorrupt
  case .unopenable: .attachmentStateUnopenable
  case .typeMismatch: .attachmentStateTypeMismatch
  case .notAcceptedByOrganisation: .attachmentErrorNotAccepted
  case .unopenableByOrganisation: .attachmentStateUnopenableByOrganisation
  }
}

/// Whether `status` is a failure, which its line tells in the app's inline-error red, like the
/// row's own "Not sent".
public func attachmentStatusIsFailure(_ status: AttachmentStatus) -> Bool {
  switch status {
  case .corrupt, .unopenable, .typeMismatch, .notAcceptedByOrganisation,
    .unopenableByOrganisation:
    true
  default: false
  }
}

/// What a picture that did not decode says: nyx-android's `imageFailure`. The image loader refuses
/// bytes that do not fit the item's kind with `AttachmentViewError.Reason.typeMismatch`, and that
/// item shows as content that does not match its type; anything else, a damaged chunk or a
/// decoder refusal, is "Couldn't be opened".
public func imageFailure(_ error: any Error) -> AttachmentStatus {
  (error as? AttachmentViewError)?.reason == .typeMismatch ? .typeMismatch : .unopenable
}

/// A byte count as a short size, such as "1.2 MB", in decimal units: Android's
/// `Formatter.formatShortFileSize`.
public func formatShortFileSize(_ bytes: Int64) -> String {
  let formatter = ByteCountFormatter()
  formatter.countStyle = .file
  formatter.allowsNonnumericFormatting = false
  return formatter.string(fromByteCount: bytes)
}
