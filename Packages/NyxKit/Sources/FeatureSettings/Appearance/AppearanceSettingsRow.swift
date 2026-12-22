import NyxDesignSystem
import SwiftUI

/// Settings, Appearance: the same cards as the setup step, on the stored choice. nyx-android's
/// `AppearanceSettingsRow`.
public struct AppearanceSettingsRow: View {
  @State private var viewModel: AppearanceViewModel

  public init(viewModel: AppearanceViewModel) {
    _viewModel = State(initialValue: viewModel)
  }

  public var body: some View {
    ThemeChoiceCards(selected: viewModel.mode, onSelect: viewModel.select)
      .task { await viewModel.observe() }
  }
}
