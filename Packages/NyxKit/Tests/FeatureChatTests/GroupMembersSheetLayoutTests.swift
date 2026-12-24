import NyxDesignSystem
import NyxTestSupport
import SwiftUI
import Testing

@testable import FeatureChat

/// The member sheet on a phone turned sideways: nyx-android's `LandscapeLayoutUiTest`. The list
/// gives up height before the title and "Add members" leave the window.
@MainActor
struct GroupMembersSheetLayoutTests {
  @Test(
    "should keep the sheet, down to Add members, inside the window with a large group",
    arguments: LayoutHost.sidewaysPhones)
  func largeGroupFitsTheWindow(size: CGSize) throws {
    let members = (0..<20).map {
      GroupMemberUi(groupDid: "did:key:z\($0)", name: "Member \($0)", isSelf: false)
    }
    let recorder = FrameRecorder()

    LayoutHost.layOut(
      BottomSheetModal(title: "Members", onDismiss: {}, scrolls: false) {
        GroupMembersSheetContent(groupId: "group-1", members: members, onAddMembersClick: {})
          .reportsFrame("content", to: recorder)
      }
      .nyxTheme(),
      size: size, safeAreaInsets: LayoutHost.notchedLandscapeInsets)

    // The title is above the content and Add members is its last row
    let frame = try #require(recorder.frames["content"])
    #expect(frame.minY >= 0, "\(size)")
    #expect(frame.maxY <= size.height + 0.5, "\(size)")
  }
}
