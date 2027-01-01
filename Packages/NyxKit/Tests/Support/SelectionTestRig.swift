import NyxDesignSystem
import NyxDomain
import NyxFoundation
import os

/// What a list's `ConversationSelection` runs over, for the view models' tests: the fake message
/// repository its bulk writes reach, the use cases of its deletes, whistle closes and secret code,
/// each a recording stub, and a PIN step-up that accepts what is typed.
@MainActor
public final class SelectionTestRig {
  public let messages = FakeMessageRepository()
  public let deleteConversation = StubUseCase<
    DeleteConversationUseCase.Params, DeleteConversationUseCase.Result
  >(.success)
  /// The whistle closes, by conversation id.
  public let closeWhistle = StubUseCase<String, AppResult<Void>>(.success(()))
  /// Who takes over a group we administer; nobody is asked unless a test says so.
  public let askSuccessor = StubUseCase<String, SuccessorChoice?>(nil)
  public let isHiddenCodeSet = StubNoParamsUseCase(false)
  public let setHiddenCode = StubUseCase<SetHiddenCodeUseCase.Params, Void>(())
  /// Accepts `code` and nothing else.
  public let matchHiddenCode = StubUseCase<String, Bool>(answer: { $0 == SelectionTestRig.code })
  public let pinStepUp: PinStepUp
  public let errorHandler = RecordingErrorHandler()
  /// The chats that cannot be written in yet, set before a row is selected or a picker opened.
  public let chatSetups = StubChatSetups()
  /// The chats of each act on several that the selection told of.
  public nonisolated let told = OSAllocatedUnfairLock(initialState: [[String]]())

  /// The instant the rig's clock reads, in milliseconds since 1970: a mute lasts from here.
  public nonisolated static let now: Int64 = 1_700_000_000_000
  public nonisolated static let code = "4821"
  public nonisolated static let wrongCode = "9999"

  public init(pinStepUp: PinStepUp = PinStepUpTesting.stepUp()) {
    self.pinStepUp = pinStepUp
  }

  /// A selection over the rig's stubs, with a PIN prompt of its own.
  public func selection(inHiddenList: Bool = false) -> ConversationSelection {
    let closeWhistle = closeWhistle
    return ConversationSelection(
      inHiddenList: inHiddenList,
      deleteConversation: deleteConversation,
      closeWhistle: { id in
        do { return try await closeWhistle(id) } catch { return .error(.generalError()) }
      },
      change: ChangeConversationsUseCase(
        messageRepository: messages, clock: ManualClock(wallMillis: Self.now)),
      askSuccessor: askSuccessor,
      isHiddenCodeSet: isHiddenCodeSet,
      setHiddenCode: setHiddenCode,
      matchHiddenCode: matchHiddenCode,
      stepUp: pinStepUp.prompt(),
      notReady: { [chatSetups] in chatSetups.observeNotReady() }, errorHandler: errorHandler,
      spread: { [told] ids in told.withLock { $0.append(ids) } })
  }
}
