import Foundation

/// A copy `AttachmentExporter` wrote for another app: its `url` in `ExportDirectory`, the
/// `claimedType` the hand-off carries, and the item's sanitised `displayName`, for the UI only.
struct ExportedFile: Sendable, Hashable, CustomStringConvertible, CustomDebugStringConvertible {
  let url: URL
  let claimedType: String
  let displayName: String

  /// The URL, the type and the name stay out, so a copy never leaks them into a log.
  var description: String { "ExportedFile" }

  var debugDescription: String { description }
}
