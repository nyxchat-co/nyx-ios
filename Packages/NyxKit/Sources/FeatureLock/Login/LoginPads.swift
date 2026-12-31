/// The login's PIN pad and the call's, which can be mounted at once, the call's over the login's.
/// Each has a `LogInViewModel` of its own; this is what they share: which of them is in front, and
/// whether a PIN is under way on either. One per process.
///
/// A pad can take the front from the moment its screen loads until it goes, and the call's has it
/// over the login's. Leaving the app takes every pad off, and each one still mounted says it is
/// back: one whose view was removed meanwhile, with no `onDisappear`, does not.
@MainActor
public final class LoginPads {
  private struct Pad {
    weak var model: LogInViewModel?
    var isShown: Bool
  }

  /// In the order their screens last loaded or came back.
  private var pads: [Pad] = []

  public init() {}

  /// The pad's screen is up. A prompt that a pad behind the front one raised by itself comes down.
  func show(_ model: LogInViewModel) {
    pads.removeAll { $0.model == nil || $0.model === model }
    pads.append(Pad(model: model, isShown: true))
    for pad in pads where !isInFront(pad.model) { pad.model?.takeDownOwnPrompt() }
  }

  /// The pad's screen went.
  func hide(_ model: LogInViewModel) {
    for index in pads.indices where pads[index].model === model { pads[index].isShown = false }
  }

  /// The app went to the background.
  func hideAll() {
    for index in pads.indices { pads[index].isShown = false }
  }

  func isInFront(_ model: LogInViewModel?) -> Bool {
    let shown = pads.filter(\.isShown).compactMap(\.model)
    return model != nil && (shown.last { $0.isOverCall } ?? shown.last) === model
  }

  /// A PIN is being typed on a pad that is up, or checked for any pad.
  var isPinUnderWay: Bool {
    pads.contains { $0.model?.holdsAPin(isShown: $0.isShown) ?? false }
  }
}
