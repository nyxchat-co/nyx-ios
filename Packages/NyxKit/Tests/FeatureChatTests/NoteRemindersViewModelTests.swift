import NyxDomain
import NyxL10n
import NyxTestSupport
import Testing

@testable import FeatureChat

@MainActor
@Suite(.timeLimit(.minutes(1)))
struct NoteRemindersViewModelTests {
  private let set = StubUseCase<SetNoteReminderParams, NoteReminderOutcome>(.done)
  private let reminder = NoteReminder(at: 5, repeats: .weekly)

  @Test(
    "a time that is not ahead and a note that is gone are told",
    arguments: [
      (NoteReminderOutcome.pastTime, L10nKey.noteReminderPastTime),
      (.gone, .noteReminderGone),
    ])
  func refusals(outcome: NoteReminderOutcome, notice: L10nKey) async {
    set.stub(outcome)
    let vm = NoteRemindersViewModel(setReminderUseCase: set)
    let notices = StreamLog(vm.notices)

    vm.set("n1", reminder)
    #expect(await advanceUntilIdle(vm))

    #expect(await notices.waitFor(count: 1))
    #expect(notices.elements == [notice])
  }

  @Test("a write that fails for any other reason is told as a failure, not as a gone note")
  func failure() async {
    struct Broken: Error {}
    let vm = NoteRemindersViewModel(
      setReminderUseCase: StubUseCase<SetNoteReminderParams, NoteReminderOutcome>(
        throwing: Broken()))
    let notices = StreamLog(vm.notices)

    vm.set("n1", reminder)
    #expect(await advanceUntilIdle(vm))

    #expect(await notices.waitFor(count: 1))
    #expect(notices.elements == [.errorGeneralSomethingWrong])
  }
}
