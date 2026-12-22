import NyxProtocol

/// The disappearing-messages lifetime every new direct chat and group starts with, in seconds,
/// kept in the preferences under `key`: 0 for none, which is what a missing, unreadable or
/// unoffered value reads as. Read on every use, so a restored backup applies at once.
public struct NewChatTimerStore: Sendable {
  public static let key = "default_chat_timer_secs"

  private let preferences: any AutoDownloadPreferences

  public init(preferences: any AutoDownloadPreferences) {
    self.preferences = preferences
  }

  public var secs: Int {
    let stored = (try? preferences.getString(Self.key)) ?? nil
    return stored.flatMap(Int.init).flatMap { ChatTimerCodec.choices.contains($0) ? $0 : nil } ?? 0
  }

  /// Stores `secs`, one of `ChatTimerCodec.choices`.
  ///
  /// - Throws: when the preferences refuse the write.
  public func set(_ secs: Int) throws {
    try preferences.putString(Self.key, String(secs))
  }
}

/// Gives a chat that has just come to life the lifetime the user chose for new chats. The timer
/// goes the way a chosen one does (`SetChatTimerUseCase`): stored with its system line and queued
/// for the other side, where the higher revision wins if both sides had a default. A failure
/// leaves the chat without a timer; it is not the chat's failure.
public struct ApplyDefaultChatTimerUseCase: Sendable {
  private let store: NewChatTimerStore
  private let setChatTimer: SetChatTimerUseCase

  public init(store: NewChatTimerStore, setChatTimer: SetChatTimerUseCase) {
    self.store = store
    self.setChatTimer = setChatTimer
  }

  public func callAsFunction(conversationId: String) async {
    let secs = store.secs
    guard secs > 0 else { return }
    _ = try? await setChatTimer(SetChatTimerParams(conversationId: conversationId, secs: secs))
  }
}
