import NyxDomain
import Testing

@testable import FeatureChat

/// The call entries of the chat menu: a group's are never dimmed by the one-to-one availability.
@MainActor
struct ChatCallEntryTests {
  @Test(
    "only a one-to-one chat whose call cannot be placed dims its call entries",
    arguments: [
      (true, CallAvailability.notOffered, false),
      (true, .notCallable, false),
      (false, .notCallable, true),
      (false, .available, false),
    ] as [(Bool, CallAvailability, Bool)])
  func dimmed(isGroup: Bool, availability: CallAvailability, dimmed: Bool) {
    #expect(ChatScreen.callsDimmed(isGroup: isGroup, availability: availability) == dimmed)
  }
}
