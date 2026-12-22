import NyxL10n
import Testing
import UIKit

@testable import NyxAppCore

/// The layout direction follows the app language, in SwiftUI and for the views UIKit draws.
@MainActor
struct AppLayoutDirectionTests {
  @Test("only Arabic and Persian lay out from the right", arguments: AppLanguage.allCases)
  func direction(language: AppLanguage) {
    let direction = AppLayoutDirection(language)

    #expect((direction == .rightToLeft) == [.arabic, .persian].contains(language))
    #expect((direction.swiftUI == .rightToLeft) == (direction == .rightToLeft))
  }

  @Test("the UIKit attribute is forced both ways, so a system language cannot decide it")
  func attribute() {
    #expect(AppLayoutDirection.rightToLeft.semanticContentAttribute == .forceRightToLeft)
    #expect(AppLayoutDirection.leftToRight.semanticContentAttribute == .forceLeftToRight)
  }
}
