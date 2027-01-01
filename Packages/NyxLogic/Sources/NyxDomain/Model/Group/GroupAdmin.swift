/// Who administers a group as this device knows it (`docs/protocols/groups.md`, "Handing the group
/// over"), and what the admin's screens need. All false and empty for a conversation that is no
/// group we are in. Its description names no DID.
public struct GroupAdmin: Sendable, Hashable, CustomStringConvertible, CustomDebugStringConvertible
{
  /// Our own row records us as the admin.
  public var isUs: Bool
  /// The admin has left, naming nobody who is still here: the group has none. False while it is
  /// unknown who the admin is.
  public var isGone: Bool
  /// The group DIDs of the current members who can take over from us, the longest standing first.
  public var successors: [String]
  /// The other current members, who cannot: their app has not said that it knows us as the admin.
  public var unable: [String]
  /// An admin who left named us, so a member on an old version does not know that we are the admin.
  public var handedToUs: Bool
  /// Only the account's main device leaves a group it administers.
  public var onMainDevice: Bool

  public init(
    isUs: Bool = false, isGone: Bool = false, successors: [String] = [], unable: [String] = [],
    handedToUs: Bool = false, onMainDevice: Bool = true
  ) {
    self.isUs = isUs
    self.isGone = isGone
    self.successors = successors
    self.unable = unable
    self.handedToUs = handedToUs
    self.onMainDevice = onMainDevice
  }

  /// We are the admin and other members are in the group, so leaving it takes the admin away from
  /// them.
  public var leavesOthers: Bool { isUs && !(successors.isEmpty && unable.isEmpty) }

  public var description: String { "GroupAdmin(isUs=\(isUs), isGone=\(isGone))" }

  public var debugDescription: String { description }
}

/// A member who can take over a group, as the chooser lists them.
public struct SuccessorCandidate: Sendable, Hashable, CustomStringConvertible,
  CustomDebugStringConvertible
{
  public var groupDid: String
  public var name: String

  public init(groupDid: String, name: String) {
    self.groupDid = groupDid
    self.name = name
  }

  // Fixed text only: the DID and the name are what this app keeps out of logs
  public var description: String { "SuccessorCandidate" }

  public var debugDescription: String { description }
}

/// Who takes over: the members who can, the group DID of the one picked (nil when nobody can), and
/// whether there are members who are not listed, on a version that takes no handover.
public struct SuccessorChoice: Sendable, Hashable, CustomStringConvertible,
  CustomDebugStringConvertible
{
  public var candidates: [SuccessorCandidate]
  public var chosen: String?
  public var someNotListed: Bool

  public init(candidates: [SuccessorCandidate], chosen: String?, someNotListed: Bool) {
    self.candidates = candidates
    self.chosen = chosen
    self.someNotListed = someNotListed
  }

  public var description: String { "SuccessorChoice(candidates=\(candidates.count))" }

  public var debugDescription: String { description }
}

/// What leaving a group, or deleting its chat, asks of its admin.
public enum LeaveAsAdmin: Sendable, Hashable {
  /// A linked device: the group is left on the main device, so the sheet only says so.
  case onMainDevice
  case choose(SuccessorChoice)

  /// What is asked of `admin`, nil when leaving takes the admin away from nobody. `members` names
  /// the group's members; `chosen` is the one the person picked, and the first who can take over is
  /// picked until they do.
  public static func asked(of admin: GroupAdmin, members: [SuccessorCandidate], chosen: String?)
    -> LeaveAsAdmin?
  {
    guard admin.leavesOthers else { return nil }
    guard admin.onMainDevice else { return .onMainDevice }
    let candidates = admin.successors.compactMap { did in
      members.first { $0.groupDid.utf8.elementsEqual(did.utf8) }
    }
    let picked =
      candidates.first { candidate in chosen?.utf8.elementsEqual(candidate.groupDid.utf8) == true }
      ?? candidates.first
    return .choose(
      SuccessorChoice(
        candidates: candidates, chosen: picked?.groupDid, someNotListed: !admin.unable.isEmpty))
  }

  /// The choice to make, nil where there is none.
  public var choice: SuccessorChoice? {
    if case .choose(let choice) = self { return choice }
    return nil
  }
}
