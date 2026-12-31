/// The link this main device has under way, as the disk has it, so that the next process ends what
/// this one began instead of listing a device that never joined. `deviceMark` is a hash of the id
/// of the device, which the key of its snapshot is made from; `sent` once the whole snapshot is
/// queued.
public struct PendingLink: Sendable, Equatable {
  public let deviceMark: String
  public let atMaximum: Bool
  public let sent: Bool

  public init(deviceMark: String, atMaximum: Bool, sent: Bool) {
    self.deviceMark = deviceMark
    self.atMaximum = atMaximum
    self.sent = sent
  }
}

/// The mark of a link that has not settled, kept where it is read before the PIN.
public protocol PendingLinkStore: Sendable {
  func get() throws -> PendingLink?

  /// Written before this returns.
  func put(_ link: PendingLink) throws

  func clear() throws
}
