/// Observes whether the mediator socket is usable: nyx-android's
/// `ObserveWebSocketConnectionUseCase`.
public struct ObserveWebSocketConnectionUseCase: NoParamsSyncUseCase {
  private let webSocketRepository: any WebSocketRepository
  private let anonymity: (any MaximumAnonymityRepository)?

  public init(
    webSocketRepository: any WebSocketRepository, anonymity: (any MaximumAnonymityRepository)? = nil
  ) {
    self.webSocketRepository = webSocketRepository
    self.anonymity = anonymity
  }

  /// `WebSocketRepository.isConnected`, the current value first and then each change: Android's
  /// `StateFlow`. Each call returns a new stream, which ends when its reader is cancelled.
  ///
  /// With the maximum anonymity mode on it reads true whatever the main socket does: a phone with
  /// only mailboxes sends from their links.
  public func callAsFunction() -> AsyncStream<Bool> {
    guard let anonymity else { return webSocketRepository.observeIsConnected() }
    let connection = webSocketRepository.observeIsConnected()
    let mode = anonymity.observe()
    let (stream, continuation) = AsyncStream.makeStream(of: Bool.self)
    let latest = Latest()
    let feed: @Sendable (Bool?, Bool?) async -> Void = { connected, modeOn in
      if let value = await latest.update(connected: connected, modeOn: modeOn) {
        continuation.yield(value)
      }
    }
    let readers = Task {
      await withTaskGroup(of: Void.self) { group in
        group.addTask { for await value in connection { await feed(value, nil) } }
        group.addTask { for await value in mode { await feed(nil, value) } }
      }
      continuation.finish()
    }
    continuation.onTermination = { _ in readers.cancel() }
    return stream
  }

  /// The two inputs, and the last answer given, so an unchanged answer is not yielded again.
  private actor Latest {
    private var connected: Bool?
    private var modeOn: Bool?
    private var given: Bool?

    func update(connected: Bool?, modeOn: Bool?) -> Bool? {
      if let connected { self.connected = connected }
      if let modeOn { self.modeOn = modeOn }
      guard let current = self.connected else { return nil }
      let value = current || self.modeOn == true
      if value == given { return nil }
      given = value
      return value
    }
  }
}
