import NyxDomain
import NyxFoundation
import NyxPersistence
import NyxTestSupport
import os

@testable import NyxData

/// A `JoinAccountUseCase` with what the container gives it, over a test database and fakes. A
/// second one over the same database and mark is the process that comes after the first one ended.
struct JoinRig {
  let marker: MemoryJoinMarker
  let progress: JoinProgress
  let confirmation: JoinConfirmation
  let leaver: ErasingLeaver
  let join: JoinAccountUseCase

  init(
    db: TestDatabase, outbox: SyncOutbox, transport: any DeviceLinkTransport,
    env: any LinkEnvironment, archive: any LinkArchive,
    signer: any ListSigner = FakeLinkSigner(), rootMover: any LinkedRootMover = NoRootMover(),
    marker: MemoryJoinMarker = MemoryJoinMarker(), setupComplete: Bool = false,
    restorePending: Bool = false, sleeper: any Clock<Duration> = ContinuousClock(),
    isolated: any IsolatedMailboxes = NoIsolatedMailboxes()
  ) {
    let roots = OwnRoots(conversations: db.conversations, groupMembers: db.groupMembers)
    let minter = DeviceMinter(
      roots: roots, transport: transport, store: db.deviceStore, outbox: outbox,
      directory: db.devices, closer: FakeCloser(),
      anonymity: FixedAnonymity(isOn: (env as? LevelEnvironment)?.chosen == .maximum),
      levelChosen: { true }, pairIsMailbox: { _ in true })
    let stage = try? marker.stage()
    let progress = JoinProgress(
      workHold: BackupWorkHold(), startsOver: stage == .paired || stage == .filed)
    let confirmation = JoinConfirmation(
      env: env, store: db.deviceStore, roots: roots, minter: minter, outbox: outbox,
      sleeper: sleeper)
    let leaver = ErasingLeaver(marker: marker)
    let unfinished = UnfinishedJoin(
      store: db.deviceStore, transport: transport, outbox: outbox,
      owed: OwedUnlinks(
        store: db.deviceStore, transport: transport, isolated: NoIsolatedMailboxes()),
      roots: roots, marker: marker, confirmation: confirmation,
      recovery: FakeRestoreRecovery(pending: restorePending),
      isSetupComplete: { setupComplete }, leaver: { leaver }, sleeper: sleeper)
    self.marker = marker
    self.progress = progress
    self.confirmation = confirmation
    self.leaver = leaver
    join = JoinAccountUseCase(
      env: env, transport: transport, store: db.deviceStore, archive: archive, minter: minter,
      signer: signer, ratchet: { fatalError("no spare to start") }, progress: progress,
      rootMover: rootMover, marker: marker, confirmation: confirmation, unfinished: unfinished,
      firstWrites: FirstWriteWait(
        store: db.deviceStore, isolated: isolated, clock: ManualClock(wallMillis: 10_000)),
      sleeper: sleeper)
  }
}

/// A `DeviceLeaver` whose erase takes the mark with it, as the wipe takes the preferences.
final class ErasingLeaver: DeviceLeaver {
  private let asked = OSAllocatedUnfairLock(initialState: [ErasedNotice?]())
  private let marker: MemoryJoinMarker

  init(marker: MemoryJoinMarker) {
    self.marker = marker
  }

  /// The notice of each time it was asked to leave.
  var notices: [ErasedNotice?] { asked.withLock { $0 } }

  func leave(notice: ErasedNotice?) async {
    asked.withLock { $0.append(notice) }
    try? marker.finish()
  }
}
