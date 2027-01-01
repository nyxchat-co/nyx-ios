import NyxDomain

/// One person the user can invite to a group.
///
/// Candidates come from existing DIRECT conversations: a group invite travels over the pairwise
/// channel we already share with someone, so anyone we have never chatted with is unreachable.
public struct MemberCandidate: Sendable, Hashable, CustomStringConvertible,
  CustomDebugStringConvertible
{
  public var conversationId: String
  /// The other participant's DID in our one-to-one conversation. This is the address the invite is
  /// sent to, and it doubles as the selection key.
  public var pairwiseDid: String
  /// The name shown for the person: the nickname, else the one they chose.
  public var displayName: String
  /// The name they chose, which the invite carries: a nickname stays on this phone.
  public var ownName: String
  public var picture: AttachmentImageRef?

  public init(
    conversationId: String, pairwiseDid: String, displayName: String, ownName: String,
    picture: AttachmentImageRef? = nil
  ) {
    self.conversationId = conversationId
    self.pairwiseDid = pairwiseDid
    self.displayName = displayName
    self.ownName = ownName
    self.picture = picture
  }

  // Fixed text only: the DID and the name are what this app keeps out of logs
  public var description: String { "MemberCandidate(hasPicture=\(picture != nil))" }

  public var debugDescription: String { description }
}

/// The state of the group member picker.
///
/// Four render paths: loading, the candidate list, the empty state (no one to invite), and the
/// load-failure state.
///
/// The sets hold pairwise DIDs; membership is decided by UTF-16 code units, as Kotlin compares
/// strings, through `contains(_:_:)`.
public struct GroupMembersUiState: Sendable, Hashable {
  public var groupId = ""
  public var isLoading = true
  public var loadFailed = false
  public var candidates: [MemberCandidate] = []
  public var searchQuery = ""
  public var selectedDids: Set<String> = []
  /// Pairwise DIDs that have an invite of ours to this group still waiting for an answer.
  ///
  /// They stay in the list but cannot be picked: hiding someone the user is scrolling for reads as
  /// a missing contact rather than as "already handled".
  public var invitedDids: Set<String> = []
  /// Pairwise DIDs of the contacts we know are current members of this group. Like `invitedDids`
  /// they stay in the list but cannot be picked. A member who left is not here, and can be invited
  /// again.
  public var memberDids: Set<String> = []
  /// Pairwise DIDs of the contacts the group's creator removed, whom only the creator may invite
  /// back. Empty on the creator's own device. They stay in the list but cannot be picked.
  public var removedDids: Set<String> = []
  public var isInviting = false
  /// DIDs whose invite failed on the last attempt. They stay selected so a retry is one tap.
  public var failedDids: Set<String> = []
  /// True when every invite in the last attempt failed, so nothing reached the group.
  public var allInvitesFailed = false
  /// A new group with another's members: only our contacts among them can be invited, and the
  /// picker says so.
  public var contactsOnly = false

  public init(
    groupId: String = "", searchQuery: String = "", selectedDids: Set<String> = [],
    contactsOnly: Bool = false
  ) {
    self.contactsOnly = contactsOnly
    self.groupId = groupId
    self.searchQuery = searchQuery
    self.selectedDids = selectedDids
  }

  /// The candidates matching the current search query, ignoring case and accents.
  public var visibleCandidates: [MemberCandidate] {
    if KotlinText.isBlank(searchQuery) { return candidates }
    let matches = SearchText.matcher(for: searchQuery)
    return candidates.filter { matches($0.displayName) || matches($0.ownName) }
  }

  public var selectedCount: Int { selectedDids.count }

  public var hasSelection: Bool { !selectedDids.isEmpty }

  /// No DIRECT conversations at all: there is nobody who could be invited.
  public var showEmptyState: Bool { !isLoading && !loadFailed && candidates.isEmpty }

  /// There are candidates, but the search query excludes all of them.
  public var showNoMatches: Bool {
    !isLoading && !loadFailed && !candidates.isEmpty && visibleCandidates.isEmpty
  }

  public var canInvite: Bool { hasSelection && !isInviting }

  /// True when this person already has an invite for the group waiting; picking them sends it again.
  public func isAlreadyInvited(_ pairwiseDid: String) -> Bool {
    Self.contains(invitedDids, pairwiseDid)
  }

  /// True when this person is a current member of the group and cannot be picked.
  public func isAlreadyInGroup(_ pairwiseDid: String) -> Bool {
    Self.contains(memberDids, pairwiseDid)
  }

  /// True when the group's creator removed this person, and only the creator may invite them back.
  public func isRemovedByCreator(_ pairwiseDid: String) -> Bool {
    Self.contains(removedDids, pairwiseDid)
  }

  /// True when this person can be selected for an invite.
  public func isPickable(_ pairwiseDid: String) -> Bool {
    !isAlreadyInGroup(pairwiseDid) && !isRemovedByCreator(pairwiseDid)
  }

  public func isSelected(_ pairwiseDid: String) -> Bool {
    Self.contains(selectedDids, pairwiseDid)
  }

  /// Whether this person's invite failed on the last attempt.
  public func inviteFailed(_ pairwiseDid: String) -> Bool {
    Self.contains(failedDids, pairwiseDid)
  }

  /// The names of the people whose invite failed, in list order, for the partial-failure message.
  public var failedNames: [String] {
    candidates.filter { Self.contains(failedDids, $0.pairwiseDid) }.map(\.displayName)
  }

  /// Kotlin's `did in dids`: a DID of `dids` with the same UTF-16 code units.
  static func contains(_ dids: Set<String>, _ did: String) -> Bool {
    dids.contains { KotlinText.equals($0, did) }
  }
}
