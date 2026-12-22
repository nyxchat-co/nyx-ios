import NyxDesignSystem
import NyxL10n
import SwiftUI

/// The attach sheet (`docs/protocols/attachments.md`, "On the device"): the in-app camera, the
/// photo picker and the document picker, as three rows of the same sheet the chat menu uses.
///
/// The sheet decides nothing about kinds itself: what each picker returns is read when it comes
/// back, and the camera hands its frame over in memory. An entry whose callback is nil is
/// left out: a whistle thread offers the camera and the photos only while its organisation receives
/// images, and the files only while it receives files.
struct AttachSheet: View {
  let onDismiss: () -> Void
  let onCameraClick: (() -> Void)?
  let onPhotosClick: (() -> Void)?
  let onFilesClick: (() -> Void)?

  var body: some View {
    BottomSheetModal(title: L10n.string(.attachmentSheetTitle), onDismiss: onDismiss) {
      AttachSheetContent(
        onCameraClick: onCameraClick, onPhotosClick: onPhotosClick, onFilesClick: onFilesClick)
    }
  }
}

/// The entries, without the sheet chrome: nyx-android's `AttachSheetContent`. One with a nil
/// callback is left out. The inset matches the chat menu's item list, so the two sheets line up.
struct AttachSheetContent: View {
  let onCameraClick: (() -> Void)?
  let onPhotosClick: (() -> Void)?
  let onFilesClick: (() -> Void)?

  /// One entry of the sheet: its label, glyph and callback.
  struct Entry {
    let label: L10nKey
    let icon: NyxIcon
    let action: () -> Void
  }

  /// The entries drawn, in order: the camera, the photos and the files, each while it has a
  /// callback.
  var entries: [Entry] {
    var entries: [Entry] = []
    if let onCameraClick {
      entries.append(
        Entry(label: .attachmentSheetCamera, icon: .camera, action: onCameraClick))
    }
    if let onPhotosClick {
      entries.append(
        Entry(label: .attachmentSheetPhotos, icon: .photo, action: onPhotosClick))
    }
    if let onFilesClick {
      entries.append(Entry(label: .attachmentSheetFiles, icon: .paperclip, action: onFilesClick))
    }
    return entries
  }

  var body: some View {
    VStack(spacing: 0) {
      ForEach(entries, id: \.label) { entry in
        ChatMenuItem(label: L10n.string(entry.label), icon: entry.icon, action: entry.action)
      }
    }
    .frame(maxWidth: .infinity)
    .padding(.horizontal, NyxDimensions.paddingSmall)
  }
}

#Preview("AttachSheet") {
  AttachSheet(onDismiss: {}, onCameraClick: {}, onPhotosClick: {}, onFilesClick: {})
    .background(NyxPalette.dark.background.color)
    .nyxTheme()
}
