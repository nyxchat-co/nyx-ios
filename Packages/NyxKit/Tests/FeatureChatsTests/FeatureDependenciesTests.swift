import NyxDesignSystem
import NyxDomain
import NyxL10n
import Testing

/// The type names a feature module sees. A feature module imports NyxDomain, NyxDesignSystem and
/// NyxL10n together (`featureDependencies` in `Package.swift`), as this file does. A type name that
/// two of them declare is then ambiguous wherever it is written as a type, as in a declaration or
/// a closure's signature, and this file stops compiling. An expression such as
/// `ChatMenuAction.self` would still compile, since the type checker picks between the two, so the
/// tests write each name as a type.
struct FeatureDependenciesTests {
  /// Android has one `ChatMenuAction`, the domain's, which the view models take and
  /// `ChatMenuModal` hands back. The modal's own type for the actions it draws goes by another
  /// name, `ChatMenuModalAction`, whose `chatMenuAction` is the domain's.
  @Test("should name the domain's chat menu actions without their module")
  func chatMenuAction() {
    let actions: [ChatMenuAction] = NyxDomain.ChatMenuAction.allCases
    let kotlinName: (ChatMenuAction) -> String = \.rawValue

    #expect(actions.map(kotlinName) == ["CHAT", "MUTE", "UNMUTE", "DELETE", "SEARCH"])
  }

  /// The lists' own actions, which the selection bar and the sheet of a row draw.
  @Test("should name the domain's conversation actions without their module")
  func conversationAction() {
    let actions: [ConversationAction] = NyxDomain.ConversationAction.allCases

    #expect(actions.count == 12)
    #expect(actions.filter(\.isDestructive) == [.closeWhistle, .delete])
  }
}
