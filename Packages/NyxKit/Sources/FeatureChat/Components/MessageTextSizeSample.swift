import NyxDesignSystem
import NyxDomain
import NyxL10n
import SwiftUI

/// A bubble of ours at a message text size, for the picker in Settings: nyx-android draws the same
/// `OwnMessageRow` there.
public struct MessageTextSizeSample: View {
  let size: MessageTextSize

  public init(size: MessageTextSize) {
    self.size = size
  }

  public var body: some View {
    OwnMessageRow(
      content: L10n.string(.settingsMessageTextSizeSample), time: "09:16", status: .sent,
      startsRun: true
    )
    .environment(\.messageTextScale, CGFloat(size.scale))
  }
}
