/// Marks the packs of a frame that is no message of the user: with it set, `RatchetSealer` asks no
/// device of a linked account for a session. An `init` is a frame that travels alone
/// (navia's `docs/protocol.md`, 7.6), and what the frame says can wait for the session that the
/// next real message to that device starts, or the spare it was handed.
public enum NoDeviceInit {
  @TaskLocal public static var active = false
}
