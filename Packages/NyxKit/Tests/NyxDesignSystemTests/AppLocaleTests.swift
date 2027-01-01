import NyxTestSupport
import SwiftUI
import Testing
import UIKit

@testable import NyxDesignSystem
@testable import NyxL10n

/// The app's locale in a view tree: the environment and UIKit's date pickers, which SwiftUI draws
/// from the environment.
@MainActor
struct AppLocaleTests {
  private final class Seen {
    var root: Locale?
  }

  private struct Probe: View {
    let record: (Locale) -> Void
    @Environment(\.locale) private var locale

    var body: some View {
      record(locale)
      return Color.clear
    }
  }

  private struct Screen: View {
    let seen: Seen

    var body: some View {
      VStack {
        Probe { seen.root = $0 }
        DatePicker("", selection: .constant(Date()), displayedComponents: .hourAndMinute)
          .datePickerStyle(.wheel)
      }
    }
  }

  private func localizer(phone: String) throws -> Localizer {
    let defaults = try #require(UserDefaults(suiteName: "AppLocaleTests.\(UUID().uuidString)"))
    return Localizer(
      defaults: defaults, systemLanguages: { [] }, phoneLocale: { Locale(identifier: phone) })
  }

  private func datePicker(in view: UIView) -> UIDatePicker? {
    (view as? UIDatePicker) ?? view.subviews.lazy.compactMap { datePicker(in: $0) }.first
  }

  @Test("the screen and its picker take the picked language and follow a switch")
  func followsThePick() throws {
    let localizer = try localizer(phone: "en_US")
    localizer.preferredLanguage = .russian
    let seen = Seen()
    let host = WindowHost(Screen(seen: seen).appLocale(localizer))
    host.show()
    defer { host.hide() }
    let picker = try #require(datePicker(in: host.rootWindow))
    #expect(seen.root?.language.languageCode == .russian)
    #expect(picker.locale?.language.languageCode == .russian)

    localizer.preferredLanguage = .serbian
    host.settle()

    #expect(seen.root?.language.script == .latin)
    #expect(picker.locale?.language.languageCode == .serbian)
  }

  @Test("the picker counts in the Gregorian calendar in every language, as the texts do")
  func pickerCalendar() throws {
    let localizer = try localizer(phone: "en_US")
    localizer.preferredLanguage = .persian
    let host = WindowHost(Screen(seen: Seen()).appLocale(localizer))
    host.show()
    defer { host.hide() }

    let picker = try #require(datePicker(in: host.rootWindow))

    #expect(picker.locale?.language.languageCode == .persian)
    #expect(picker.calendar.identifier == .gregorian)
  }

  @Test(
    "the time wheel counts hours as the phone does",
    arguments: [("en_US", 3), ("en_US@hours=h23", 2), ("sr_RS", 2), ("sr_RS@hours=h12", 3)])
  func wheelClock(phone: String, columns: Int) throws {
    let localizer = try localizer(phone: phone)
    localizer.preferredLanguage = .serbian
    let host = WindowHost(Screen(seen: Seen()).appLocale(localizer))
    host.show()
    defer { host.hide() }

    let picker = try #require(datePicker(in: host.rootWindow))
    let columnsView = try #require(wheel(in: picker))

    #expect(columnsView.numberOfComponents == columns)
  }

  private func wheel(in view: UIView) -> UIPickerView? {
    (view as? UIPickerView) ?? view.subviews.lazy.compactMap { wheel(in: $0) }.first
  }
}
