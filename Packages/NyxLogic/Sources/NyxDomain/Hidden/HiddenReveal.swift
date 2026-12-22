/// Whether the hidden list is open right now: nyx-android's `HiddenReveal`. Process memory only:
/// nothing about it is written anywhere. It ends when the chat list is shown again, at the app lock
/// and with the process.
public final class HiddenReveal: AppLockCleanup, Sendable {
  private let cell = StateCell(false)

  public init() {}

  /// Whether the hidden list may be open, read again on every change.
  public var revealed: AsyncStream<Bool> { cell.observe() }

  /// The current answer.
  public var isRevealed: Bool { cell.value }

  /// The right code was typed and its row tapped: the hidden list may open.
  public func reveal() {
    cell.value = true
  }

  /// The hidden list must close.
  public func conceal() {
    cell.value = false
  }

  @MainActor public func onLocked() {
    conceal()
  }
}
