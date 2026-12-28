import NyxFoundation
import NyxOnion

/// Starts Tor when the person answers a push's ring, while the PIN is still to come, so the dial
/// that follows it finds the client running. Only the client starts: no port is opened, so the
/// mediator hears nothing before the PIN, and nothing here needs a key or the database.
///
/// The privacy level is readable only while the phone is unlocked. In a process that has not read
/// it yet nothing starts at the Answer, and `phoneUnlocked()` tries again.
public actor RingTorWarmup {
  private let tor: TorController
  private let bridges: @Sendable () async throws -> TorBridgeChoice
  private let isTor: @Sendable () -> Bool
  /// One change of the hold at a time; the last wish wins.
  private let changes = AsyncLock()
  private var isWanted = false
  private var isHeld = false

  public init(
    tor: TorController, bridges: @escaping @Sendable () async throws -> TorBridgeChoice,
    isTor: @escaping @Sendable () -> Bool
  ) {
    self.tor = tor
    self.bridges = bridges
    self.isTor = isTor
  }

  /// Whether an answered ring waits for its call. Returns at once.
  public func want(_ wanted: Bool) {
    isWanted = wanted
    Task { await settle() }
  }

  public func phoneUnlocked() {
    Task { await settle() }
  }

  private func settle() async {
    try? await changes.withLock {
      guard isWanted != isHeld else { return }
      guard isWanted else { return await letGo() }
      guard isTor() else { return }
      isHeld = true
      // The background may have left the client asleep
      await tor.holdAwake()
      // The dial after the PIN starts it again
      do { try await tor.start(choice: bridges, hold: .ring) } catch { await letGo() }
    }
  }

  private func letGo() async {
    isHeld = false
    await tor.release(.ring)
    await tor.releaseAwake()
  }
}
