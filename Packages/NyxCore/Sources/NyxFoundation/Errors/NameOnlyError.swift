/// An error that every log line, banner and domain error names by its `failureName` alone, since
/// its message and values can quote a DID, a key or a path: Navia's `DidCommError`, which nyx-android
/// reads as `javaClass.simpleName` where it would read `message`.
///
/// `LogSanitizer.describeError(_:)` writes only the name of such an error, and so do
/// `errorTypeName(_:)` and `throwableMessage(_:)` in the domain, so no layer above the one that
/// conforms can pass the text on.
public protocol NameOnlyError: Error {
  /// The name the error is written as: stable text that holds nothing from the failure itself.
  var failureName: String { get }
}
