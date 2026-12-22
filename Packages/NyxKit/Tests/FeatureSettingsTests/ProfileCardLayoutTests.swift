import NyxDesignSystem
import NyxTestSupport
import SwiftUI
import Testing

@testable import FeatureSettings

/// Where the display name's editor puts its field and its two buttons.
@MainActor
struct ProfileCardLayoutTests {
  private static let size = CGSize(width: 390, height: 300)

  private static func laidOut(isEditing: Bool = true) -> [ProfileCard.Part: CGRect] {
    var frames: [ProfileCard.Part: CGRect] = [:]
    let card = ProfileCard(
      displayName: "Mark Anderson", avatarUrl: nil, picture: nil, isSavingPicture: false,
      isEditing: isEditing, draft: "Mark",
      isSaving: false, avatarContentDescription: "Avatar", displayNameLabel: "Display name",
      placeholder: "Name", editActionLabel: "Edit", saveActionLabel: "Save",
      cancelActionLabel: "Cancel", onEditClick: {}, onDraftChange: { _ in }, onSave: {},
      onCancel: {}, onPictureChosen: { _ in }, onPictureRemoved: {}, onFrame: { frames[$0] = $1 }
    )
    .nyxTheme()
    LayoutHost.layOut(card, size: size)
    return frames
  }

  @Test("the cancel and the save button sit together, the save button at the trailing edge")
  func buttonsAreAdjacent() throws {
    let frames = Self.laidOut()
    let cancel = try #require(frames[.cancel])
    let save = try #require(frames[.save])

    #expect(cancel.maxX == save.minX)
    #expect(save.maxX == Self.size.width - NyxDimensions.settingsRowHorizontalPadding)
    #expect(cancel.minY == save.minY && cancel.height == save.height)
  }

  @Test("the name field takes the width the buttons leave")
  func fieldTakesTheRest() throws {
    let frames = Self.laidOut()
    let field = try #require(frames[.field])
    let cancel = try #require(frames[.cancel])

    // The card's spacing between the column of the name and the controls is all that stays
    #expect(field.maxX + NyxDimensions.spacingMedium == cancel.minX)
    // And it starts where the avatar's column ends, so nothing else is between them
    #expect(field.minX < cancel.minX - 100)
  }

  @Test("the editor's controls report nothing while the name is not being edited")
  func notEditing() {
    let frames = Self.laidOut(isEditing: false)

    #expect(frames[.field] == nil && frames[.cancel] == nil && frames[.save] == nil)
  }
}
