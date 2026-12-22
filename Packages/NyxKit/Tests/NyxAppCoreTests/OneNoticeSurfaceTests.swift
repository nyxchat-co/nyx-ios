import Testing

/// Source ratchet for the app's one feedback surface: the glass banner of `InAppNotifier`. A copy,
/// a save or a failed action is told through it, so no screen overlays a toast of its own, in a
/// different place and style from the others. The port of nyx-android's `OneNoticeSurfaceTest`.
struct OneNoticeSurfaceTests {
  private static var toast: Regex<Substring> {
    /\bToast\b|\bToastView\b|\bTransientToast\w*|\bshowToast\b/
  }

  @Test("no toast overlay is built anywhere in the app")
  func noToastIsBuilt() throws {
    let offenders = try SourceScan.files(matching: Self.toast)

    #expect(offenders.isEmpty, "feedback outside the in-app notifier: \(offenders.sorted())")
  }

  @Test("the scan sees what it forbids")
  func scanSeesWhatItForbids() {
    let source = """
      // Toast in a comment
      @State private var toast: Toast?
      ToastView(text: toast.text)
      showToast(text)
      """

    #expect(
      SourceScan.references(in: source, Self.toast).map(\.name) == [
        "Toast", "ToastView", "showToast",
      ])
  }
}
