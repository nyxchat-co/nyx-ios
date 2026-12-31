import NyxDomain
import NyxFoundation
import NyxPersistence
import NyxProtocol

/// The last step of a join: the main device answers the first DID this device made with a signed
/// list that names it, and only then is this device a part of the account. A main device signs no
/// list for an account with no chats: that asks for no answer. At Maximum the report of a new
/// mailbox waits until the link of the pair next comes up by itself, which can be a day, so there
/// the join is complete once the first mailbox is made and its report is queued with it.
/// nyx-android's `JoinConfirmation`.
public actor JoinConfirmation {
  /// How long a pass waits for a list before it sends its reports again.
  static let retry: Duration = .seconds(15)
  /// How often the wait looks whether anything moved.
  static let look: Duration = .seconds(5)

  private let env: any LinkEnvironment
  private let store: DeviceStore
  private let roots: OwnRoots
  private let minter: DeviceMinter
  private let outbox: SyncOutbox
  private let sleeper: any Clock<Duration>
  private let named = StateCell(false)
  private let complete = StateCell(false)
  private var heard = 0
  private var passes: Task<Void, Never>?
  private let log = NyxLog(.chat)

  public init(
    env: any LinkEnvironment, store: DeviceStore, roots: OwnRoots, minter: DeviceMinter,
    outbox: SyncOutbox, sleeper: any Clock<Duration> = ContinuousClock()
  ) {
    self.env = env
    self.store = store
    self.roots = roots
    self.minter = minter
    self.outbox = outbox
    self.sleeper = sleeper
  }

  /// Forgets what the join before this one was told.
  func reset() {
    stop()
    named.value = false
    complete.value = false
  }

  /// Ends the passes that make the DIDs.
  func stop() {
    passes?.cancel()
    passes = nil
  }

  /// Lists of the main device came, whether or not they name this device.
  func onLists() { heard += 1 }

  /// A list of the main device names the DID of this device under its root.
  func onNamed() {
    named.value = true
    complete.value = true
  }

  /// Makes the DIDs and returns true as soon as the join is complete, however much of a pass is
  /// left: that goes on. False when nothing moved for `LinkCodec.joinConfirm`: no DID was made,
  /// nothing left this device and no list came. A large account on a slow line may take longer
  /// than that as a whole.
  func wait() async -> Bool {
    passes?.cancel()
    passes = Task { await makeDids() }
    var before = await standing(Standing())
    var quiet = Duration.zero
    while quiet < LinkCodec.joinConfirm, !Task.isCancelled {
      if await isSet(complete, within: Self.look) { return true }
      let now = await standing(before)
      quiet = now.isAhead(of: before) ? .zero : quiet + Self.look
      before = now
    }
    stop()
    return false
  }

  private func makeDids() async {
    while !Task.isCancelled {
      await mint()
      if Task.isCancelled { return }
      if await isComplete() {
        complete.value = true
        return
      }
      if await isSet(named, within: Self.retry) { return }
      if Task.isCancelled { return }
      await outbox.flush()
    }
  }

  private func isSet(_ cell: StateCell<Bool>, within limit: Duration) async -> Bool {
    _ = await bounded(limit, on: sleeper) {
      for await value in cell.observe() where value { return true }
      return false
    }
    return cell.value
  }

  /// How far the last stage got: the DIDs made, the items still owed to the main device and how
  /// often it was heard.
  private struct Standing {
    var made = 0
    var owed = 0
    var heard = 0

    func isAhead(of before: Standing) -> Bool {
      made > before.made || owed < before.owed || heard > before.heard
    }
  }

  private func standing(_ before: Standing) async -> Standing {
    do {
      let made = try await store.thisDevices().count
      var owed = 0
      for main in try await store.ownDevices() where main.main {
        guard let count = await outbox.owedCount(deviceId: main.id) else { return before }
        owed += count
      }
      return Standing(made: made, owed: owed, heard: heard)
    } catch {
      log.warning("The last stage of a join was not read: \(errorTypeName(error))")
      return before
    }
  }

  private func isComplete() async -> Bool {
    do {
      if named.value { return true }
      if try await roots.all().isEmpty { return true }
      if try await store.thisDevices().isEmpty { return false }
      return await env.level() == .maximum
    } catch {
      log.warning("The last stage of a join was not read: \(errorTypeName(error))")
      return false
    }
  }

  /// Whether the join of a device that a process before this one filed the account on was
  /// complete. The mark of a join can outlast it: the process ends between the list and the mark.
  func wasComplete() async throws -> Bool {
    let ours = try await store.thisDevices()
    for device in ours {
      if let list = try await store.list(root: device.rootDid), list.own,
        DeviceListBlob.devices(of: list.blob).contains(device.deviceDid)
      {
        return true
      }
    }
    if try await roots.all().isEmpty { return true }
    return await env.level() == .maximum && !ours.isEmpty
  }

  /// At Maximum one, a mailbox: several at once would tie them together, and the rest follow on
  /// the schedule of the chat moves.
  private func mint() async {
    do {
      let limit =
        await env.level() == .maximum ? DeviceMinter.chatsAtMaximum : DeviceMinter.maxPerPass
      try await minter.mintAll(limit: limit)
    } catch {
      log.warning("Minting the device DIDs failed: \(errorTypeName(error))")
    }
  }
}
