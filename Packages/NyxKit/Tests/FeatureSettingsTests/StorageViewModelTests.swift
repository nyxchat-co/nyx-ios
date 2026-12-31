import NyxDomain
import NyxTestSupport
import Testing

@testable import FeatureSettings

/// What the storage view models read, as a test sets it.
@MainActor
struct StorageFixture {
  static let day: Int64 = 24 * 60 * 60 * 1_000

  struct Failure: Error {}

  static let totals = StorageTotals(messagesBytes: 3_000, mediaBytes: 40_000, cacheBytes: 500)
  static let chat = ChatStorageUsage(
    conversationId: "c1", name: "Mira", type: .direct, messageCount: 12, mediaBytes: 9_000)

  let repository = FakeStorageRepository()
  let settings = InMemoryStorageSettings()
  let scheduler = CountingScheduler()
  let clock = FixedClock(now: 500 * StorageFixture.day)

  init() {
    repository.totalsAnswer = Self.totals
    repository.chats = [Self.chat]
  }

  func makeStorageViewModel() -> StorageViewModel {
    StorageViewModel(
      getUsage: GetStorageUsageUseCase(repository: repository),
      deleteOldMedia: DeleteOldMediaUseCase(repository: repository, clock: clock),
      getAutoDelete: GetAutoDeletePeriodUseCase(settings: settings),
      setAutoDelete: SetAutoDeletePeriodUseCase(settings: settings, scheduler: scheduler),
      runAutoDelete: RunAutoDeleteUseCase(
        settings: settings, repository: repository, clock: clock))
  }

  func loadedStorageViewModel() async -> StorageViewModel {
    let viewModel = makeStorageViewModel()
    viewModel.refresh()
    await advanceUntilIdle(viewModel)
    return viewModel
  }

  func makeChatViewModel(conversationId: String = "c1") -> StorageChatViewModel {
    StorageChatViewModel(
      conversationId: conversationId,
      getChatUsage: GetChatStorageUsageUseCase(repository: repository),
      deleteOldMedia: DeleteOldMediaUseCase(repository: repository, clock: clock),
      clearChat: ClearChatOnThisPhoneUseCase(repository: repository))
  }

  func loadedChatViewModel(conversationId: String = "c1") async -> StorageChatViewModel {
    let viewModel = makeChatViewModel(conversationId: conversationId)
    viewModel.onAppear()
    await advanceUntilIdle(viewModel)
    return viewModel
  }
}

/// Settings, Storage: iOS's own view model tests (Android has none for it, `docs/parity.md`,
/// Storage).
@MainActor
@Suite(.timeLimit(.minutes(1)))
struct StorageViewModelTests {
  private let fixture = StorageFixture()

  @Test("should read nothing until the screen asks")
  func readsNothingInInit() async {
    let viewModel = fixture.makeStorageViewModel()
    await advanceUntilIdle(viewModel)

    #expect(viewModel.state.isLoading)
    #expect(viewModel.state.usage == nil)
    #expect(fixture.repository.totalsReads == 0)
  }

  @Test("should show the usage and the auto-delete setting once the screen asks")
  func showsUsage() async {
    fixture.settings.autoDelete = .days90

    let viewModel = await fixture.loadedStorageViewModel()

    #expect(!viewModel.state.isLoading)
    let expected = StorageUsage(totals: StorageFixture.totals, chats: [StorageFixture.chat])
    #expect(viewModel.state.usage == expected)
    #expect(viewModel.state.autoDelete == .days90)
    #expect(viewModel.state.notice == nil)
  }

  @Test("should say so, and show no usage, when the usage cannot be read")
  func usageFails() async {
    fixture.repository.failure = StorageFixture.Failure()

    let viewModel = await fixture.loadedStorageViewModel()

    #expect(!viewModel.state.isLoading)
    #expect(viewModel.state.usage == nil)
    #expect(viewModel.state.notice == .failed)
  }

  @Test("should read the usage again on each refresh")
  func refreshesAgain() async {
    let viewModel = await fixture.loadedStorageViewModel()
    fixture.repository.totalsAnswer = StorageTotals(
      messagesBytes: 1, mediaBytes: 2, cacheBytes: 3)

    viewModel.refresh()
    await advanceUntilIdle(viewModel)

    #expect(viewModel.state.usage?.totals.totalBytes == 6)
  }

  @Test("should hold the picked age until it is confirmed, and drop it when dismissed")
  func holdsPendingAge() async {
    let viewModel = await fixture.loadedStorageViewModel()

    viewModel.onDeleteMediaAgeChosen(.days90)
    #expect(viewModel.state.pendingMediaAge == .days90)
    #expect(fixture.repository.removals.isEmpty)

    viewModel.onDeleteMediaDismissed()
    #expect(viewModel.state.pendingMediaAge == nil)
    viewModel.onDeleteMediaConfirmed()
    await advanceUntilIdle(viewModel)
    #expect(fixture.repository.removals.isEmpty)
  }

  @Test("should delete the media older than the confirmed age, say how much, and read again")
  func deletesMedia() async {
    fixture.repository.removal = MediaRemoval(items: 3, bytes: 7_000)
    let viewModel = await fixture.loadedStorageViewModel()
    let readsBefore = fixture.repository.totalsReads

    viewModel.onDeleteMediaAgeChosen(.days30)
    viewModel.onDeleteMediaConfirmed()
    #expect(viewModel.state.isWorking)
    #expect(viewModel.state.pendingMediaAge == nil)
    await advanceUntilIdle(viewModel)

    let cutoff = fixture.clock.now - 30 * StorageFixture.day
    #expect(fixture.repository.removals.map(\.olderThan) == [cutoff])
    #expect(fixture.repository.removals.map(\.conversationId) == [nil])
    #expect(viewModel.state.notice == .mediaRemoved(bytes: 7_000))
    #expect(!viewModel.state.isWorking)
    #expect(fixture.repository.totalsReads > readsBefore)
  }

  @Test("should delete every item of the phone for all media")
  func deletesAllMedia() async {
    fixture.repository.removal = MediaRemoval(items: 1, bytes: 1)
    let viewModel = await fixture.loadedStorageViewModel()

    viewModel.onDeleteMediaAgeChosen(.all)
    viewModel.onDeleteMediaConfirmed()
    await advanceUntilIdle(viewModel)

    #expect(fixture.repository.removals.map(\.olderThan) == [Int64.max])
  }

  @Test("should say there is nothing to remove when no item was")
  func nothingToRemove() async {
    let viewModel = await fixture.loadedStorageViewModel()

    viewModel.onDeleteMediaAgeChosen(.year1)
    viewModel.onDeleteMediaConfirmed()
    await advanceUntilIdle(viewModel)

    #expect(viewModel.state.notice == .nothingToRemove)
  }

  @Test("should say something went wrong, and stop working, when the deletion fails")
  func deletionFails() async {
    let viewModel = await fixture.loadedStorageViewModel()
    fixture.repository.failure = StorageFixture.Failure()

    viewModel.onDeleteMediaAgeChosen(.days30)
    viewModel.onDeleteMediaConfirmed()
    await advanceUntilIdle(viewModel)

    #expect(viewModel.state.notice == .failed)
    #expect(!viewModel.state.isWorking)
  }

  @Test("should delete once however often the confirmation is tapped")
  func deletesOnce() async {
    fixture.repository.removal = MediaRemoval(items: 1, bytes: 1)
    let viewModel = await fixture.loadedStorageViewModel()

    viewModel.onDeleteMediaAgeChosen(.days30)
    viewModel.onDeleteMediaConfirmed()
    viewModel.onDeleteMediaConfirmed()
    await advanceUntilIdle(viewModel)

    #expect(fixture.repository.removals.count == 1)
  }

  @Test("should store the auto-delete period, schedule the work and show it")
  func choosesAutoDelete() async {
    fixture.settings.autoDelete = .days30
    let viewModel = await fixture.loadedStorageViewModel()

    viewModel.onAutoDeleteChosen(.year1)

    #expect(viewModel.state.autoDelete == .year1)
    #expect(fixture.settings.autoDelete == .year1)
    #expect(fixture.scheduler.refreshes == 1)
    #expect(viewModel.state.pendingAutoDelete == nil)
  }

  @Test("should ask before a shorter auto-delete period, then save it and delete at once")
  func confirmsShorterAutoDelete() async {
    fixture.settings.autoDelete = .year1
    let viewModel = await fixture.loadedStorageViewModel()

    viewModel.onAutoDeleteChosen(.days30)

    #expect(viewModel.state.pendingAutoDelete == .days30)
    #expect(fixture.settings.autoDelete == .year1)
    #expect(fixture.settings.lastAutoDelete == nil)

    viewModel.onAutoDeleteConfirmed()
    await advanceUntilIdle(viewModel)

    #expect(viewModel.state.pendingAutoDelete == nil)
    #expect(viewModel.state.autoDelete == .days30)
    #expect(fixture.settings.autoDelete == .days30)
    #expect(fixture.settings.lastAutoDelete != nil)
  }

  @Test("should clear the notice once it has been shown")
  func clearsNotice() async {
    let viewModel = await fixture.loadedStorageViewModel()
    viewModel.onDeleteMediaAgeChosen(.days30)
    viewModel.onDeleteMediaConfirmed()
    await advanceUntilIdle(viewModel)
    #expect(viewModel.state.notice != nil)

    viewModel.onNoticeShown()

    #expect(viewModel.state.notice == nil)
  }
}

/// Settings, Storage, one chat: iOS's own view model tests.
@MainActor
@Suite(.timeLimit(.minutes(1)))
struct StorageChatViewModelTests {
  private let fixture = StorageFixture()

  @Test("should read nothing until the screen appears, and only once")
  func readsOnFirstAppear() async {
    let viewModel = fixture.makeChatViewModel()
    #expect(viewModel.state.isLoading)

    viewModel.onAppear()
    await advanceUntilIdle(viewModel)
    #expect(viewModel.state.usage == StorageFixture.chat)
    #expect(!viewModel.state.isLoading)

    fixture.repository.chats = []
    viewModel.onAppear()
    await advanceUntilIdle(viewModel)
    #expect(viewModel.state.usage == StorageFixture.chat)
    #expect(!viewModel.state.isGone)
  }

  @Test("should leave once the chat is gone from the chats using storage")
  func chatGone() async {
    let viewModel = await fixture.loadedChatViewModel(conversationId: "other")

    #expect(viewModel.state.isGone)
    #expect(viewModel.state.usage == nil)
  }

  @Test("should say so when the usage cannot be read")
  func usageFails() async {
    fixture.repository.failure = StorageFixture.Failure()

    let viewModel = await fixture.loadedChatViewModel()

    #expect(viewModel.state.notice == .failed)
    #expect(!viewModel.state.isGone)
  }

  @Test("should ask before it deletes the chat's media, and delete only that chat's")
  func deletesChatMedia() async {
    fixture.repository.removal = MediaRemoval(items: 2, bytes: 4_000)
    let viewModel = await fixture.loadedChatViewModel()

    viewModel.onDeleteMediaAgeChosen(.days90)
    #expect(viewModel.state.confirmation == .deleteMedia(.days90))
    #expect(fixture.repository.removals.isEmpty)

    viewModel.onConfirmed()
    await advanceUntilIdle(viewModel)

    #expect(fixture.repository.removals.map(\.conversationId) == ["c1"])
    let cutoff = fixture.clock.now - 90 * StorageFixture.day
    #expect(fixture.repository.removals.map(\.olderThan) == [cutoff])
    #expect(viewModel.state.notice == .mediaRemoved(bytes: 4_000))
    #expect(viewModel.state.confirmation == nil)
  }

  @Test("should ask before it clears the chat, and clear only that chat")
  func clearsChat() async {
    fixture.repository.cleared = ClearChatResult(messages: 12, mediaBytes: 9_000)
    let viewModel = await fixture.loadedChatViewModel()

    viewModel.onClearChatClicked()
    #expect(viewModel.state.confirmation == .clearChat)
    #expect(fixture.repository.clears.isEmpty)

    viewModel.onConfirmed()
    await advanceUntilIdle(viewModel)

    #expect(fixture.repository.clears == ["c1"])
    #expect(viewModel.state.notice == .chatCleared)
  }

  @Test("should say there is nothing to remove for a chat with no messages")
  func clearsEmptyChat() async {
    let viewModel = await fixture.loadedChatViewModel()

    viewModel.onClearChatClicked()
    viewModel.onConfirmed()
    await advanceUntilIdle(viewModel)

    #expect(viewModel.state.notice == .nothingToRemove)
  }

  @Test("should do nothing when the confirmation is dismissed")
  func dismissed() async {
    let viewModel = await fixture.loadedChatViewModel()

    viewModel.onClearChatClicked()
    viewModel.onConfirmationDismissed()
    viewModel.onConfirmed()
    await advanceUntilIdle(viewModel)

    #expect(viewModel.state.confirmation == nil)
    #expect(fixture.repository.clears.isEmpty)
    #expect(!viewModel.state.isWorking)
  }

  @Test("should say something went wrong when the action fails")
  func actionFails() async {
    let viewModel = await fixture.loadedChatViewModel()
    fixture.repository.failure = StorageFixture.Failure()

    viewModel.onClearChatClicked()
    viewModel.onConfirmed()
    await advanceUntilIdle(viewModel)

    #expect(viewModel.state.notice == .failed)
    #expect(!viewModel.state.isWorking)
  }

  @Test("should clear once however often the confirmation is tapped")
  func clearsOnce() async {
    fixture.repository.cleared = ClearChatResult(messages: 1, mediaBytes: 0)
    let viewModel = await fixture.loadedChatViewModel()

    viewModel.onClearChatClicked()
    viewModel.onConfirmed()
    viewModel.onConfirmed()
    await advanceUntilIdle(viewModel)

    #expect(fixture.repository.clears == ["c1"])
  }
}

/// The signed-in shell's start of the daily storage work.
@MainActor
@Suite(.timeLimit(.minutes(1)))
struct StorageWorkViewModelTests {
  private let fixture = StorageFixture()

  private func makeViewModel(
    usable: Bool = true, opening: FakeSessionOpening = FakeSessionOpening()
  ) -> StorageWorkViewModel {
    let session = FakeSessionUsable()
    session.usable = usable
    let job = AutoDeleteJob(session: session) {
      RunAutoDeleteUseCase(
        settings: fixture.settings, repository: fixture.repository, clock: fixture.clock)
    }
    return StorageWorkViewModel(
      startStorageWork: StartStorageWorkUseCase(
        reminder: fixture.settings, storage: fixture.settings, clock: fixture.clock,
        scheduler: fixture.scheduler,
        session: opening, autoDelete: job),
      runMessageExpiry: RunMessageExpiryUseCase(
        session: FakeSessionOpening(), usable: session,
        lifetimes: { FakeMessageLifetimeRepository() }, visibility: FakeAppVisibility(),
        clock: fixture.clock),
      runScheduledSend: RunScheduledSendUseCase(
        session: FakeSessionOpening(), usable: session, scheduled: Self.noScheduledMessages,
        sendDue: SendDueScheduledMessagesUseCase(
          session: session, scheduled: Self.noScheduledMessages,
          clock: fixture.clock, spread: { _ in }),
        visibility: FakeAppVisibility(), clock: fixture.clock),
      runNoteReminders: RunNoteRemindersUseCase(
        session: FakeSessionOpening(), usable: session,
        reminders: { FakeNoteReminderRepository() }, scheduler: RecordingNoteReminderScheduler(),
        visibility: FakeAppVisibility(), prompter: RecordingNotificationPermissionPrompter(),
        clock: fixture.clock))
  }

  /// The scheduled sends are not under test here: their repository is never reached.
  private static let noScheduledMessages: @Sendable () throws -> any ScheduledMessageRepository = {
    throw ScheduledMessagesNotUsed()
  }

  @Test("should schedule nothing until the shell starts it")
  func startsNothingInInit() async {
    let viewModel = makeViewModel()
    await advanceUntilIdle(viewModel)

    #expect(fixture.scheduler.refreshes == 0)
  }

  @Test("should schedule the work once however often the shell starts it")
  func startsOnce() async {
    let viewModel = makeViewModel()

    viewModel.start()
    viewModel.start()
    #expect(await waitUntil { fixture.scheduler.refreshes >= 1 })
    #expect(!(await waitUntil(timeout: .milliseconds(200)) { fixture.scheduler.refreshes > 1 }))

    #expect(fixture.scheduler.refreshes == 1)
  }

  @Test("should run the auto-delete pass that is due when the shell starts it")
  func runsDuePass() async {
    fixture.settings.autoDelete = .days30
    let viewModel = makeViewModel()

    viewModel.start()
    #expect(await waitUntil { !fixture.repository.autoDeleteCutoffs.isEmpty })

    #expect(fixture.repository.autoDeleteCutoffs == [fixture.clock.now - 30 * StorageFixture.day])
  }

  @Test("should delete nothing when the session is not usable")
  func noSession() async {
    fixture.settings.autoDelete = .days30
    let viewModel = makeViewModel(usable: false)

    viewModel.start()
    #expect(await waitUntil { fixture.scheduler.refreshes >= 1 })
    #expect(
      !(await waitUntil(timeout: .milliseconds(200)) {
        !fixture.repository.autoDeleteCutoffs.isEmpty
      }))

    #expect(fixture.repository.autoDeleteCutoffs.isEmpty)
  }

  @Test("should run the pass once Navia has opened, not skip it for good when the shell is first")
  func runsThePassOnceTheSessionOpens() async {
    fixture.settings.autoDelete = .days30
    let opening = FakeSessionOpening(open: false)
    let viewModel = makeViewModel(opening: opening)

    viewModel.start()
    // The shell started while Navia was still opening: the schedule is made, the pass waits
    let deadline = ContinuousClock.now.advanced(by: .seconds(5))
    while opening.waits == 0, ContinuousClock.now < deadline { await Task.yield() }
    #expect(opening.waits == 1)
    #expect(fixture.scheduler.refreshes == 1)
    #expect(fixture.repository.autoDeleteCutoffs.isEmpty)

    opening.open()
    #expect(await waitUntil { fixture.settings.lastAutoDelete == fixture.clock.now })

    #expect(fixture.repository.autoDeleteCutoffs == [fixture.clock.now - 30 * StorageFixture.day])
    #expect(fixture.settings.lastAutoDelete == fixture.clock.now)
  }

  @Test("should not wait for the session when no pass is due")
  func doesNotWaitWithoutAPass() async {
    let opening = FakeSessionOpening(open: false)
    let viewModel = makeViewModel(opening: opening)

    viewModel.start()
    #expect(await waitUntil { fixture.scheduler.refreshes >= 1 })

    #expect(opening.waits == 0)
    #expect(fixture.scheduler.refreshes == 1)
  }
}

private struct ScheduledMessagesNotUsed: Error {}
