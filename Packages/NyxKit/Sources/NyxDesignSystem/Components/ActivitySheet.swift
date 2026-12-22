import SwiftUI
import UIKit

/// The system share sheet over `items`, for a share that starts from a tap on a button of ours
/// instead of from a `ShareLink`: the caller does its work first, then shows the sheet.
public struct ActivitySheet: UIViewControllerRepresentable {
  let items: [Any]

  public init(items: [Any]) {
    self.items = items
  }

  public func makeUIViewController(context: Context) -> UIActivityViewController {
    UIActivityViewController(activityItems: items, applicationActivities: nil)
  }

  public func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}
}
