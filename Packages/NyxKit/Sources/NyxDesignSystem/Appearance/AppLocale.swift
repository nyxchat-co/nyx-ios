import NyxL10n
import SwiftUI

extension View {
  /// Gives this view tree the app's locale (`Localizer.locale`) and its calendar, which SwiftUI's date pickers and
  /// format styles would otherwise take from the phone. Every tree of its own needs it.
  public func appLocale(_ localizer: Localizer = .shared) -> some View {
    modifier(AppLocaleModifier(localizer: localizer))
  }
}

private struct AppLocaleModifier: ViewModifier {
  let localizer: Localizer

  /// The phone's, read so that a change of its clock or region draws this again.
  @Environment(\.locale) private var phone

  func body(content: Content) -> some View {
    _ = phone
    let locale = localizer.locale
    // A date picker draws the calendar of the environment, not the one of its locale
    return content.environment(\.locale, locale).environment(\.calendar, locale.calendar)
  }
}
