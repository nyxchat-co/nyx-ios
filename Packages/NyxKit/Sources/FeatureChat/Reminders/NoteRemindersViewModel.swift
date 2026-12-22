import Foundation
import NyxDomain
import NyxFoundation
import NyxL10n
import Observation

/// Sets and removes the reminders of the notes of one chat screen. The write runs to its end even
/// when the screen goes; a refusal is told through `notices`.
@MainActor
@Observable
public final class NoteRemindersViewModel: BaseViewModel {
  @ObservationIgnored private let setReminderUseCase:
    any UseCase<SetNoteReminderParams, NoteReminderOutcome>
  @ObservationIgnored private let noticeSource = ViewModelEvents<L10nKey>()

  public init(
    setReminderUseCase: any UseCase<SetNoteReminderParams, NoteReminderOutcome>,
    globalErrorHandler: (any ErrorHandler)? = nil
  ) {
    self.setReminderUseCase = setReminderUseCase
    super.init(logCategory: .chat, globalErrorHandler: globalErrorHandler)
  }

  /// One-shot refusals, as keys.
  public var notices: AsyncStream<L10nKey> { noticeSource.stream }

  /// Sets the reminder of `messageId`, or removes it when `reminder` is nil.
  func set(_ messageId: String, _ reminder: NoteReminder?) {
    launchWithErrorHandling { [self] in
      do {
        switch try await setReminderUseCase(
          SetNoteReminderParams(messageId: messageId, reminder: reminder))
        {
        case .done: break
        case .pastTime: noticeSource.send(.noteReminderPastTime)
        case .gone: noticeSource.send(.noteReminderGone)
        }
      } catch is CancellationError {
        throw CancellationError()
      } catch {
        log.error("Reminder not set: \(errorTypeName(error))")
        noticeSource.send(.errorGeneralSomethingWrong)
      }
    }
  }
}
