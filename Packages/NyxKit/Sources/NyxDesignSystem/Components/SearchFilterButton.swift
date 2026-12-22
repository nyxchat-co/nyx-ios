import NyxDomain
import NyxL10n
import SwiftUI

/// A filter of the search results on the Chats tab: `FilterButton`
/// labelled with the filter's name, which hands the filter back. Android draws the same two pills
/// as `FilterButton.kt` does, from a copy of its code.
public struct SearchFilterButton: View {
  let searchFilter: SearchFilter
  let isSelected: Bool
  let onClick: (SearchFilter) -> Void

  public init(
    searchFilter: SearchFilter,
    isSelected: Bool,
    onClick: @escaping (SearchFilter) -> Void
  ) {
    self.searchFilter = searchFilter
    self.isSelected = isSelected
    self.onClick = onClick
  }

  public var body: some View {
    FilterButton(
      L10n.string(Self.labelKey(forDisplayNameKey: searchFilter.displayNameKey)),
      isSelected: isSelected
    ) {
      onClick(searchFilter)
    }
  }

  /// The key of the name a filter's `displayNameKey` names: `getStringResource`, which falls back
  /// to `filter_messages` for a key it does not know.
  static func labelKey(forDisplayNameKey key: String) -> L10nKey {
    switch key {
    case "filter_messages": return .filterMessages
    case "filter_groups": return .filterGroups
    case "filter_people": return .filterPeople
    default: return .filterMessages
    }
  }
}

#Preview("SearchFilterButton") {
  HStack(spacing: .ui(12)) {
    SearchFilterButton(searchFilter: .messages, isSelected: false) { _ in }
    SearchFilterButton(searchFilter: .groups, isSelected: false) { _ in }
    SearchFilterButton(searchFilter: .people, isSelected: true) { _ in }
  }
  .frame(maxWidth: .infinity, maxHeight: .infinity)
  .background(NyxPalette.dark.background)
  .nyxTheme()
}
