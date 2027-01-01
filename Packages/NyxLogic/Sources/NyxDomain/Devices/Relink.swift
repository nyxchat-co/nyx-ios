/// A linked device the Maximum level asks the person about.
public struct RelinkDevice: Sendable, Hashable, Identifiable {
  public let id: String
  public let name: String

  public init(id: String, name: String) {
    self.id = id
    self.name = name
  }
}

/// What the Maximum level asks of what was linked below it: `devices` this main device unlinks, or
/// `thisDevice` on a linked one. nyx-android's `RelinkNeed`.
///
/// Such a device's pair to the main one is no mailbox: at Maximum it makes none, and works there only
/// once it is linked again. `asksByChat` says that this is a linked device whose chats can be asked
/// for one by one.
public struct RelinkNeed: Sendable, Hashable {
  public let devices: [RelinkDevice]
  public let thisDevice: Bool

  public let asksByChat: Bool

  public init(devices: [RelinkDevice] = [], thisDevice: Bool = false, asksByChat: Bool = false) {
    self.devices = devices
    self.thisDevice = thisDevice
    self.asksByChat = asksByChat
  }
}

/// What the screens ask about the devices linked below Maximum.
public protocol RelinkService: Sendable {
  /// What a raise to Maximum asks, at whatever level this device is.
  func need() async throws -> RelinkNeed

  /// `need()` while Maximum is in force; nothing otherwise.
  func atMaximum() async throws -> RelinkNeed

  /// The devices to ask the person about: at Maximum, neither asked about before nor on the way
  /// out.
  func unasked() async throws -> [RelinkDevice]

  /// The person keeps these as they are: they are not asked about again.
  func keep(_ ids: [String]) async throws
}

/// The two steps a change of the level takes with the devices the person said to unlink.
public protocol RelinkOnRaise: Sendable {
  /// Notes the person's yes, before the level changes.
  func owe(_ ids: [String]) async throws

  /// Unlinks what is noted while Maximum is in force, and forgets it below: the raise it was part of
  /// did not happen.
  func finish() async throws
}
