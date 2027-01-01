import CryptoKit
import Foundation
import NyxFoundation
import NyxProtocol
import os

/// What the main device knows about its account when a link code is read.
public protocol LinkEnvironment: Sendable {
  /// The privacy level of the account.
  func level() async -> PrivacyLevel

  /// Whether the account may have linked devices: it has a subscription, or none is enforced.
  func subscribed() async -> Bool

  /// The name of this device, which the other end shows.
  func deviceName() -> String

  /// The platform of this device, as a link code names it.
  func platform() -> String
}

/// The wire work of a link pair: its DIDs, its session and its frames.
public protocol DeviceLinkTransport: Sendable {
  /// A new DID of ours for a link pair, not yet advertised, or nil when it could not be made. At
  /// Maximum it is a mailbox of its own, bound to no chat.
  func mintLinkDid() async -> String?

  /// Advertises `did` as a link DID (`wake: []`), once the row of its pair is stored. False when
  /// the mediator did not take it. A mailbox is never advertised, and answers true.
  func advertiseLink(_ did: String) async -> Bool

  /// The pre-key bundle of `ourDid`, its ML-KEM key parked with the mediator for a device that
  /// scanned the code to start a session from. Nil when it could not be made.
  func mintLinkBundle(ourDid: String) async -> PeerBundle?

  /// A new DID of ours for the chat `conversation`, advertised as a chat DID, or nil when it could
  /// not be made or advertised. At Maximum it is a mailbox of that chat, which advertises nothing
  /// and has no push.
  func mintDeviceDid(conversation: String) async -> String?

  /// Has the device DIDs `dids`, which are kept by now, advertised as their chats ask, and returns
  /// at once. `mintDeviceDid(conversation:)` cannot: which chat and contact a DID is for is known
  /// once it is kept, and until this the mediator refuses every call signal to it. A mailbox is
  /// never advertised.
  func deviceDidsKept(_ dids: [String])

  /// Closes the mailbox of a device DID that is no longer this device's.
  func discardDeviceDid(_ did: String) async

  /// A pre-key bundle of `ourDid` for one peer to start a session from, or nil. Each call is a
  /// bundle of its own.
  func mintBundle(ourDid: String) async -> PeerBundle?

  /// Starts the session from `ourDid` to `peerDid` out of `keys` and the ML-KEM key the mediator
  /// holds for `peerDid`. False when the key is gone, does not match or the session did not start.
  func startSession(ourDid: String, peerDid: String, keys: InviteKeys) async -> Bool

  /// Sends the DIDComm document `envelope` over a link pair.
  func send(envelope: String, ourDid: String, peerDid: String) async -> WireResult

  /// Takes a link DID out of service: no more frames from or to it. A mailbox is closed on the
  /// mediator later, at its own pace.
  func retire(ourDid: String, peerDid: String) async
}

/// The key of the snapshot archive. The archive crosses a ratchet session already, so the key only
/// has to be the one both ends can make.
public enum LinkKeys {
  public static func snapshotKey(nonce: String) -> [UInt8] {
    Array(SHA256.hash(data: Data("nyx-link-snapshot/v1\u{0}\(nonce)".utf8)))
  }
}

/// A list as the core signed it: the blob that travels and its `dl` tag.
public struct SignedList: Sendable, Equatable, CustomStringConvertible {
  public let blob: Data
  public let tag: String

  public init(blob: Data, tag: String) {
    self.blob = blob
    self.tag = tag
  }

  public var description: String { "SignedList([REDACTED])" }
}

/// The signature of the device lists of our roots, which only the main device holds the keys for.
public protocol ListSigner: Sendable {
  /// The list of `root` at `version` naming `devices` (DID and identity key), signed with the
  /// root's key.
  func sign(root: String, version: UInt32, devices: [(did: String, ik: Data)]) async throws
    -> SignedList

  /// The `dl` tag of `blob`.
  func tag(of blob: Data) async throws -> String
}

/// What the sync items that belong to calls and payments carry, handed on as they arrive: only the
/// plumbing is here, the engines that use them come with calls and pay.
public protocol DeviceTokenHooks: Sendable {
  /// `tokens` (protocol 7.7): the main device's payment tokens.
  func tokens(_ body: JSONObject) async throws

  /// `ring`: the call ring tokens of the main device.
  ///
  /// Both throw what storing them throws: the frame is acknowledged only once they are kept.
  func ring(_ body: JSONObject) async throws
}

/// Hooks that take nothing, for an install whose calls and payments do not read these items yet.
public struct NoDeviceTokenHooks: DeviceTokenHooks {
  public init() {}

  public func tokens(_ body: JSONObject) async throws {}

  public func ring(_ body: JSONObject) async throws {}
}

/// Takes this install out of its account after `unlink` or `account-delete`: closes its own
/// accounts and wipes.
public protocol DeviceLeaver: Sendable {
  /// `notice` is what Welcome says after the erase; a device that was told to leave has none.
  func leave(notice: ErasedNotice?) async
}

/// Takes the `link` and `link-accept` frames of a link pair (protocol 7.6), which arrive beside the
/// `sync` frames on the same pair.
public protocol LinkFrameHandler: Sendable {
  /// `type` is the DIDComm type of the frame, `from` and `to` its DIDs.
  func take(type: String, from: String, to: String, body: JSONValue?) async throws
}

/// Tells the other devices of the account that it is being deleted (`sync account-delete`,
/// protocol 7.7). Only the main device has any to tell.
public protocol AccountDeleteNotice: Sendable {
  func send() async
}

/// What a linked device files when the main device moves a root to a new DID (navia's
/// `docs/protocol.md`, 7.6, `did-rebind`): the devices, the chat and the lists follow the new root.
public protocol LinkedRootMover: Sendable {
  func move(old: String, new: String) async throws
}

/// How a `take-code` ended on the main device (protocol 7.7, `ask`): the id of the chat it made,
/// or why it made none.
public enum TakeCodeOutcome: Sendable, Equatable {
  case sent(String)
  /// The text is not a contact's code.
  case invalid
  /// A chat with the code's owner exists already; nothing was sent.
  case known
  case failed
}

/// What a linked device may ask the main device to do with a root (protocol 7.7, `ask`). Each
/// answers nil (or false) when it did not work.
public protocol RootOps: Sendable {
  /// A new code to show: the invite a contact scans, as the main device made it.
  func showCode() async -> String?

  /// Takes the code a contact showed, as a word code or as the text of a QR code or invite link.
  func takeCode(_ code: String) async -> TakeCodeOutcome

  /// A new group called `name` with the contacts `members` (their roots) invited; its id.
  func createGroup(name: String, members: [String]) async -> String?

  /// Invites the contacts `members` (their DIDs in our chats with them) into the group `groupId`;
  /// false when one of the invites did not go.
  func inviteToGroup(_ groupId: String, members: [String]) async -> Bool

  /// Accepts the invite a linked device asked for: the one to `groupId` from `inviterGroupDid`,
  /// or, from a 1.0 device that names neither, the one of the row `inviteId`.
  func acceptGroup(inviteId: String, groupId: String?, inviterGroupDid: String?) async -> Bool

  /// The QR text of a LAN transfer of the history, in link mode, or nil when this device cannot
  /// listen or is serving one already.
  func history() async -> String?

  /// Whether the chat still speaks from its mailbox, or may: it sends no list on an ask.
  func staysOffMain(conversationId: String) async -> Bool

  /// Sends the device lists still queued for the chat `conversationId`; the recipients whose list
  /// is still queued after.
  func announce(conversationId: String) async throws -> [String]
}

/// A direct chat has just become ACTIVE on this device. The main device gives its linked devices
/// the ring tokens of the new contact's devices, so they can call it (navia's `docs/protocol.md`,
/// 7.7, `ring`); any other device does nothing.
public protocol NewContactRings: Sendable {
  func contactActive(conversationId: String) async

  /// We asked for a chat from our DID `ownDid`, and it waits for the other person's answer.
  func contactWaiting(ownDid: String) async
}

extension NewContactRings {
  public func contactWaiting(ownDid: String) async {}
}

/// The rows of a chat made after linking, as the `contact` item carries them (navia's
/// `docs/protocol.md`, 7.7): read on the device that made the chat, filed on the other. No secret
/// of the chat travels: the pairing secret, the scan intake and nonce and the draft are blank.
public protocol ContactRowSource: Sendable {
  /// The rows of the direct chat or group `conversationId`, or nil when this device has no such
  /// chat.
  func contactRow(of conversationId: String) async -> ContactRow?

  /// Files each chat of `rows` this device does not hold yet, and changes one it holds where the
  /// item comes `fromMain`; one whose rows are not the shape of its kind is left out. The invites
  /// that wait here to a group of `rows` that we are a member of are answered. The ids of the
  /// chats that are open here by it, which need a DID of this device: not of one that waits for
  /// the other person.
  func file(_ rows: [ContactRow], fromMain: Bool) async -> [String]
}

/// How a linked device takes a contact's one-time word code: it holds no root key, so the main
/// device takes it (`ask` with `take-code`).
public protocol CodeRelay: Sendable {
  /// Whether this device is a linked one, whose codes the main device takes.
  func isLinked() async -> Bool

  /// Asks the main device to take the code written as `words`, and waits for its answer.
  func take(words: String) async -> CodeRelayAnswer

  /// Asks the main device for a new invite code to show.
  func showCode() async -> CodeRelayShown

  /// Asks the main device to take the invite a QR code or link carried, as `text`.
  func scan(text: String) async -> CodeRelayAnswer

  /// Asks the main device to make a group called `name`.
  func createGroup(name: String) async -> CodeRelayAnswer

  /// Asks the main device to accept `invite`, which it holds in a row of its own.
  func acceptGroup(_ invite: IncomingGroupInvite) async -> CodeRelayAnswer

  /// Asks the main device to invite the contact `pairwiseDid` into the group `id`.
  func inviteToGroup(id: String, pairwiseDid: String) async -> CodeRelayAnswer
}

/// A linked device holds no root key: what it does not override, the main device refuses.
extension CodeRelay {
  public func showCode() async -> CodeRelayShown { .failed }
  public func scan(text: String) async -> CodeRelayAnswer { .refused }
  public func createGroup(name: String) async -> CodeRelayAnswer { .refused }
  public func acceptGroup(_ invite: IncomingGroupInvite) async -> CodeRelayAnswer { .refused }
  public func inviteToGroup(id: String, pairwiseDid: String) async -> CodeRelayAnswer { .refused }
}

/// What came of asking the main device for a code to show.
public enum CodeRelayShown: Sendable, Equatable {
  /// The text the code's QR carries.
  case code(String)
  /// The main device does this only when the person asks it there.
  case mainOnly
  case failed
}

public enum CodeRelayAnswer: Sendable, Equatable {
  /// The main device took the code and sent the invite.
  case taken
  /// The main device is off or out of reach.
  case mainAway
  /// The text is not a contact's code.
  case invalid
  /// A chat with the code's owner exists already.
  case known
  /// The main device did not take it.
  case refused
  /// The app on the main device is too old to know the request.
  case outdated
  /// The main device does this only when the person asks it there.
  case mainOnly
  /// The clocks of the two devices are too far apart to tell a new request from an old one.
  case clocksDiffer
}

/// The archive of the snapshot that links a device (protocol 7.7), under a 32-byte key both ends
/// derive from the link nonce. Its scope is the contacts, chats, groups and device directory of the
/// account, with no message, no attachment and no secret. The restore goes onto a fresh install
/// whose PIN is set, as a backup's does, and keeps that install's own mediator account and privacy
/// level.
public protocol LinkArchive: Sendable {
  func createLink(key: [UInt8]) async -> BackupResult<Data>

  func restoreLink(_ archive: Data, key: [UInt8]) async -> BackupResult<BackupSummary>

  /// The messages and files the snapshot left out, for a linked device on the same network, written
  /// to `output` under `key`: no secret and no setting.
  func createHistory(output: any ArchiveByteSink, key: SecretBytes) async -> BackupResult<
    BackupSummary
  >

  /// Files that history into this device, which is set up already: a message it holds or one of a
  /// chat it does not know is left out, and nothing else it holds changes. `onTaken` is called
  /// once every byte of the history is here, so the device that sends it can end the transfer.
  func restoreHistory(
    input: any ArchiveByteSource, key: SecretBytes, onTaken: @Sendable () -> Void
  ) async -> BackupResult<BackupSummary>
}

/// How far a new device has got in joining an account; the "Waiting for your main device" screen
/// reads it.
public enum JoinStep: Sendable, Equatable {
  case idle
  /// The code is on the screen, waiting for the main device to scan it.
  case showingCode
  /// The main device scanned the code and the pair is made; the snapshot is on its way.
  case paired
  /// The snapshot is arriving.
  case receiving
  /// The snapshot is being filed.
  case importing
  /// The device is making its own DID for each chat.
  case minting
  case done
  /// The snapshot did not arrive intact or could not be filed; the join starts over from the code.
  case failed
  /// The join failed for what would stop the next one too, until the person has put it right.
  case blocked(JoinProblem)
  /// The main device read the code and will not link this device, for this reason.
  case refused(LinkRefusal)
  /// A join that did not finish is being undone, in this process or after the end of the one it
  /// ran in; the next starts from nothing.
  case startingOver

  /// A join is going on: a code is shown, the account is on its way in or is being taken back.
  public var underway: Bool {
    switch self {
    case .idle, .failed, .done, .refused: false
    default: true
    }
  }

  /// The main device has this device's code and the account is on its way in.
  public var arriving: Bool {
    switch self {
    case .paired, .receiving, .importing, .minting: true
    default: false
    }
  }

  var waiting: Bool { self == .paired || self == .receiving }

  var ended: Bool {
    switch self {
    case .done, .failed, .blocked, .refused, .startingOver: true
    default: false
    }
  }
}

/// What stopped a join and would stop the next one too.
public enum JoinProblem: Sendable, Equatable {
  /// The main device runs a newer Nyx, whose account this version cannot file.
  case outdated
  /// This phone has no room for the account.
  case noSpace
}

/// What runs when the connection comes up to deliver the `unlink` of removed devices that have not
/// taken it yet.
public protocol UnlinkRetry: Sendable {
  func run() async
}

public struct NoUnlinkRetry: UnlinkRetry {
  public init() {}

  public func run() async {}
}

/// The step of the join in progress, which the join writes and the screen follows. A step that
/// does not follow in time (the main device cancelled or gave up, or the snapshot stopped) ends the
/// join as `failed`; every `set` of a step restarts that clock, so a snapshot that keeps arriving
/// is not cut off. The hours the phone slept count: the main device has given up long since. The
/// import has no clock of its own: the join bounds it.
///
/// From the moment the main device has paired until the join ends, and while one is undone, it
/// holds `BackupWorkHold`, so the close of a session after an app lock waits for it.
///
/// A join that ended (`failed`, `blocked`, `done`, `refused` or `startingOver`) takes no step but a
/// new start, `idle` or `showingCode`, and the undo, `startingOver`; so a late step cannot undo its
/// end. A clock that has run out fails only the step that armed it.
public final class JoinProgress: Sendable {
  private struct Arming {
    var generation = 0
    var watchdog: Task<Void, Never>?
    var since = Duration.zero
    var holding = false
  }

  private let cell: StateCell<JoinStep>
  private let arming = OSAllocatedUnfairLock(initialState: Arming())
  private let workHold: BackupWorkHold
  private let elapsed: @Sendable () -> Duration
  private let sleep: @Sendable (Duration) async throws -> Void

  /// `startsOver` when a join a process before this one did not finish is still to be undone: until
  /// it is, what is here is not an account's.
  public init<Sleeper: Clock>(
    workHold: BackupWorkHold, startsOver: Bool = false, sleeper: Sleeper = ContinuousClock()
  ) where Sleeper.Duration == Duration {
    self.workHold = workHold
    let start = sleeper.now
    elapsed = { start.duration(to: sleeper.now) }
    sleep = { try await sleeper.sleep(for: $0) }
    cell = StateCell<JoinStep>(.idle)
    if startsOver { set(.startingOver) }
  }

  public var step: JoinStep { cell.value }

  public func observe() -> AsyncStream<JoinStep> { cell.observe() }

  /// True when `step` was taken.
  @discardableResult
  public func set(_ step: JoinStep) -> Bool {
    arming.withLock { arm(step, &$0) }
  }

  /// Moves to `next` only if the join is at `step` still; false when it is not.
  @discardableResult
  public func advance(from step: JoinStep, to next: JoinStep) -> Bool {
    arming.withLock { arming in
      guard cell.value == step else { return false }
      return arm(next, &arming)
    }
  }

  /// Ends the join, unless it has ended already. `problem` is what would stop the next one too.
  public func fail(_ problem: JoinProblem? = nil) {
    arming.withLock { arming in
      guard !cell.value.ended else { return }
      _ = arm(problem.map { JoinStep.blocked($0) } ?? .failed, &arming)
    }
  }

  /// The join that was being undone turned out to be complete, or to be none of this install's.
  public func settle() {
    set(.idle)
    set(.done)
  }

  /// Fails a join whose main device has been quiet for too long, for a chunk that comes before the
  /// clock of a phone that slept has fired.
  public func failIfStalled() {
    arming.withLock { arming in
      guard cell.value.waiting, elapsed() - arming.since >= LinkCodec.joinStall else { return }
      _ = arm(.failed, &arming)
    }
  }

  private func arm(_ step: JoinStep, _ arming: inout Arming) -> Bool {
    if cell.value.ended {
      guard step == .idle || step == .showingCode || step == .startingOver else { return false }
    }
    let hold = step.arriving || step == .startingOver
    if hold && !arming.holding { workHold.acquire() }
    if !hold && arming.holding { workHold.release() }
    arming.holding = hold
    cell.value = step
    arming.since = elapsed()
    arming.generation += 1
    arming.watchdog?.cancel()
    let generation = arming.generation
    arming.watchdog =
      step.waiting
      ? Task { [weak self, sleep] in
        guard (try? await sleep(LinkCodec.joinStall)) != nil else { return }
        self?.expire(generation)
      } : nil
    return true
  }

  private func expire(_ generation: Int) {
    arming.withLock { arming in
      guard arming.generation == generation else { return }
      _ = arm(.failed, &arming)
    }
  }
}

/// Where a link the main device started has got to. The Linked devices screen shows a spinner and
/// Cancel while it is `active`.
public enum LinkStage: Sendable, Equatable {
  case idle
  /// `link` is on its way or sent; the new device has not answered.
  case waiting
  /// The new device answered and the snapshot is being made.
  case preparing
  /// The snapshot is queued and leaving.
  case sending
  /// The snapshot is out; the new device is filing it and making its DIDs.
  case settling
  /// The link made no progress and was undone; the screen says so once.
  case failed

  public var active: Bool { self != .idle && self != .failed }
}

/// What the onboarding screen "This is a linked device" reads and does.
public protocol JoinFlow: Sendable {
  /// The code to show, or nil when a link DID could not be made.
  func showCode() async -> String?

  /// Gives up the join: nothing of the code is left to answer.
  func cancel() async

  /// After a login: whether a join is still to be finished or undone here.
  func isPending() async -> Bool
}

/// One linked device in the list. `pending` is a device that has been scanned and has not answered
/// yet.
public struct LinkedDeviceRow: Sendable, Hashable, Identifiable {
  public let id: String
  public let name: String
  public let platform: String
  public let pending: Bool
  /// It has given no closing, so removing it cannot cut it off at the mediator.
  public let cannotBeCut: Bool

  public init(
    id: String, name: String, platform: String, pending: Bool, cannotBeCut: Bool = false
  ) {
    self.id = id
    self.name = name
    self.platform = platform
    self.pending = pending
    self.cannotBeCut = cannotBeCut
  }
}

/// What is left of the removals of devices.
public struct RemovalStatus: Sendable, Equatable {
  /// Contacts, chat by chat, that have not been told of a removed device yet.
  public let untold: Int
  /// The closings of a removed device are held.
  public let held: Bool
  /// A contact not told yet waits for the next message to it.
  public let waiting: Bool

  public init(untold: Int = 0, held: Bool = false, waiting: Bool = false) {
    self.untold = untold
    self.held = held
    self.waiting = waiting
  }

  /// Whether saying that a removed device was lost or stolen would still send something.
  public var mayDeclare: Bool { held || waiting }
}

/// What reading a link code on the Linked devices screen led to.
public enum LinkCheck: Sendable, Equatable {
  /// The text is no link code.
  case notACode
  case refused(LinkRefusal)
  case ok(LinkCode)
}

/// What linking a device led to.
public enum LinkOutcome: Sendable, Equatable {
  case linked
  case refused(LinkRefusal)
  /// The new device could not be reached; nothing is left of the attempt.
  case failed
}

/// What removing a linked device led to.
public enum UnlinkOutcome: Sendable, Equatable {
  /// The device was told and is gone.
  case removed
  /// The device was removed, but it was not reached: it wipes itself only if it hears of the
  /// unlink.
  case removedUnreached
  /// This device is not the main one, or the device is not one of the account's.
  case refused
  /// The removal could not be read or stored: the device stays.
  case failed
}

/// What the Linked devices screen reads and does, on the main device.
public protocol LinkedDevicesService: Sendable {
  /// Whether this device is the main one.
  func isMain() async -> Bool

  /// The linked devices of the account, oldest first.
  func devices() async -> [LinkedDeviceRow]

  func check(_ text: String) async -> LinkCheck

  func link(_ code: LinkCode) async -> LinkOutcome

  /// Removes the device. With `lost` the person says it was lost or stolen: it is cut off now
  /// and every contact is told now.
  func unlink(_ id: String, lost: Bool) async -> UnlinkOutcome

  /// Whether the account is at maximum anonymity, where cutting a device off costs something else.
  func isMaximum() async -> Bool

  func removal() async -> RemovalStatus

  /// A device removed before was lost or stolen.
  func declareLost() async

  /// Where the link the main device started has got to.
  func linkStage() async -> LinkStage

  /// Ends the link by hand: the snapshot stops and the pair is dropped.
  func cancelLink() async

  /// The screen showed the failure of a link.
  func failureShown() async

  /// Drops a pair that was scanned and never answered, left behind by a process that ended mid-link.
  func dropStale() async
}
