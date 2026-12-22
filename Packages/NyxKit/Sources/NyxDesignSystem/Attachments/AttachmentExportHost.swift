import NyxDomain
import NyxL10n
import NyxProtocol
import SwiftUI

/// Starts what an export takes out of the app (`docs/protocols/attachments.md`, "On the device"):
/// the share sheet of "Open with" and "Share", and the document picker of "Save to device". It is
/// the iOS side of nyx-android's `ExportHandoffContracts` and `SaveDocumentContract`, which the
/// composition root wires to the attachment layer's `ShareSheetExport` and `DocumentPickerExport`;
/// a screen gets it from the environment (`attachmentExportLauncher`).
@MainActor
public protocol AttachmentExportLauncher: AnyObject, Sendable {
  /// Offers `ticket`'s copy to other apps through the share sheet, and returns once the sheet is
  /// gone, whatever the user did there, with the hand-off ended, so its copy is gone:
  /// `ShareSheetExport.present(_:)`.
  ///
  /// - Throws: when the sheet could not be made for `ticket`, before anything showed, or the
  ///   hand-off could not be ended.
  func deliver(_ ticket: ExportHandoff) async throws

  /// Saves `request`'s item where the user picks, as the document it names: writes the item
  /// through the export's save into a document of its own, raises the document picker over that
  /// document, and deletes it once the picker is gone: `DocumentPickerExport.save(attachmentId:as:)`.
  ///
  /// - Returns: `ExportAttachmentResult.saved` once the user picked where it went;
  ///   `ExportAttachmentResult.refused` as the save refused, with no picker shown; nil when the
  ///   user cancelled the picker, or it was gone or not shown without their pick.
  /// - Throws: what making or writing the document throws.
  func save(_ request: ExportSaveRequest) async throws -> ExportAttachmentResult?
}

private struct AttachmentExportLauncherKey: EnvironmentKey {
  static let defaultValue: (any AttachmentExportLauncher)? = nil
}

extension EnvironmentValues {
  /// What `AttachmentExportHost` starts an export with; nil until the composition root sets it,
  /// when every launch fails as no app taking it.
  public var attachmentExportLauncher: (any AttachmentExportLauncher)? {
    get { self[AttachmentExportLauncherKey.self] }
    set { self[AttachmentExportLauncherKey.self] = newValue }
  }
}

/// The screen's half of an export, without the views: what the export asks to start is started
/// once through the screen's launcher, and its result goes back to the export.
/// `AttachmentExportHost` drives it from its view's lifecycle; tests drive it directly.
@MainActor
public final class AttachmentExportHostDriver {
  private let export: AttachmentExportController
  private let launcher: (any AttachmentExportLauncher)?

  public init(export: AttachmentExportController, launcher: (any AttachmentExportLauncher)?) {
    self.export = export
    self.launcher = launcher
  }

  /// The screen became active or stopped being: on appearing in the active scene, and on
  /// disappearing or the scene leaving the foreground.
  public func onScreenActive(_ active: Bool) {
    export.onScreenActive(active)
  }

  /// Starts what the export asks to start now, if anything.
  public func launchPending() {
    export.launch(with: launcher)
  }
}

/// The screen's half of an export (`docs/protocols/attachments.md`, "On the device"), for the chat
/// and the viewer alike: nyx-android's `AttachmentExportHost`. It shows the menu and the
/// confirmation while `export` has them up, starts what `export` asks to start through the
/// environment's launcher once and reports it, and shows while a copy or a save is being prepared.
///
/// The host tells `export` whether the screen is active, so nothing starts in another app once the
/// user has left the screen. It draws over the whole screen, so a screen places it above its
/// content.
public struct AttachmentExportHost: View {
  let export: AttachmentExportController

  @Environment(\.attachmentExportLauncher) private var launcher
  @Environment(\.scenePhase) private var scenePhase
  @State private var isOnScreen = false

  public init(export: AttachmentExportController) {
    self.export = export
  }

  public var body: some View {
    let state = export.state
    let driver = AttachmentExportHostDriver(export: export, launcher: launcher)
    ZStack {
      if state.preparing {
        ExportPreparingIndicator()
          .frame(maxWidth: .infinity, maxHeight: .infinity)
      }
      if let menu = state.menu {
        AttachmentExportSheet(menu: menu, onAction: export.choose, onDismiss: export.dismissMenu)
      }
      if let confirmation = state.confirmation {
        ExportConfirmationModal(
          action: confirmation.action,
          warning: confirmation.warning,
          onConfirm: export.confirm,
          onDismiss: export.dismissConfirmation)
      }
    }
    .onAppear {
      isOnScreen = true
      driver.onScreenActive(scenePhase == .active)
    }
    .onDisappear {
      isOnScreen = false
      driver.onScreenActive(false)
    }
    .onChange(of: scenePhase) { _, phase in
      driver.onScreenActive(isOnScreen && phase == .active)
    }
    .onChange(of: state.launch, initial: true) { _, launch in
      if launch != nil { driver.launchPending() }
    }
  }
}

/// The export menu of a received item (`docs/protocols/attachments.md`, "On the device"):
/// nyx-android's `AttachmentExportSheet`. The sheet the chat menu uses, titled by the item, with an
/// entry per action the item offers, in the menu's order.
public struct AttachmentExportSheet: View {
  let menu: ExportMenuUi
  let onAction: (ExportAction) -> Void
  let onDismiss: () -> Void

  public init(
    menu: ExportMenuUi, onAction: @escaping (ExportAction) -> Void,
    onDismiss: @escaping () -> Void
  ) {
    self.menu = menu
    self.onAction = onAction
    self.onDismiss = onDismiss
  }

  public var body: some View {
    BottomSheetModal(title: exportMenuTitle(menu.item), onDismiss: onDismiss) {
      AttachmentExportSheetContent(actions: menu.actions, onAction: onAction)
    }
  }
}

/// The entries of the export menu, without the sheet chrome: nyx-android's
/// `AttachmentExportSheetContent`. The inset matches the chat menu's item list.
public struct AttachmentExportSheetContent: View {
  let actions: [ExportAction]
  let onAction: (ExportAction) -> Void

  public init(actions: [ExportAction], onAction: @escaping (ExportAction) -> Void) {
    self.actions = actions
    self.onAction = onAction
  }

  public var body: some View {
    VStack(spacing: 0) {
      ForEach(actions.map(ExportMenuEntry.init), id: \.action) { entry in
        ChatMenuItem(label: L10n.string(entry.label), icon: entry.icon) { onAction(entry.action) }
      }
    }
    .frame(maxWidth: .infinity)
    .padding(.horizontal, NyxDimensions.paddingSmall)
  }

}

/// One entry of the export menu: its action, label and glyph.
public struct ExportMenuEntry: Sendable, Hashable {
  public let action: ExportAction
  public let label: L10nKey
  public let icon: NyxIcon

  public init(_ action: ExportAction) {
    self.action = action
    switch action {
    case .openWith:
      label = .attachmentExportOpenWith
      icon = .externalLink
    case .share:
      label = .attachmentExportShare
      icon = .share
    case .save:
      label = .attachmentExportSave
      icon = .deviceFloppy
    }
  }
}

/// The menu's title: the item's name, or what it is when it has none. nyx-android's
/// `exportMenuTitle`.
public func exportMenuTitle(_ item: AttachmentUi) -> String {
  if let name = item.name { return name }
  return switch item.kind {
  case .image: L10n.string(.attachmentPreviewPhoto)
  case .video: L10n.string(.attachmentPreviewVideo)
  case .voice: L10n.string(.attachmentPreviewVoice)
  case .file: L10n.string(.attachmentPreviewFile)
  }
}

/// The keys of the confirmation an "Open with" or a "Share" asks for first
/// (`docs/protocols/attachments.md`, "On the device"), in the order they are shown: none for
/// `ExportWarning.none`, the other-app line for a file, and the office line after it for an OOXML
/// or ODF document.
public func exportConfirmationLines(_ warning: ExportWarning) -> [L10nKey] {
  switch warning {
  case .none: []
  case .otherApp: [.attachmentExportWarningOtherApp]
  case .officeDocument: [.attachmentExportWarningOtherApp, .attachmentExportWarningOffice]
  }
}

/// The title of the confirmation of `action`.
public func exportConfirmationTitle(_ action: ExportAction) -> L10nKey {
  action == .share ? .attachmentExportConfirmShareTitle : .attachmentExportConfirmOpenTitle
}

/// Asks before an "Open with" or a "Share" sends a file to another app
/// (`docs/protocols/attachments.md`, "On the device", "Confirmation"): nyx-android's
/// `ExportConfirmationModal`. The title names the action, the lines say what the other app may do,
/// and Cancel and Continue answer. Only Continue calls `onConfirm`.
public struct ExportConfirmationModal: View {
  let action: ExportAction
  let warning: ExportWarning
  let onConfirm: () -> Void
  let onDismiss: () -> Void

  @Environment(\.nyxTheme) private var theme

  public init(
    action: ExportAction, warning: ExportWarning, onConfirm: @escaping () -> Void,
    onDismiss: @escaping () -> Void
  ) {
    self.action = action
    self.warning = warning
    self.onConfirm = onConfirm
    self.onDismiss = onDismiss
  }

  public var body: some View {
    let scheme = theme.colorScheme
    WhistleConfirmationDialog(
      cancelText: L10n.string(.attachmentExportCancel),
      confirmText: L10n.string(.attachmentExportContinue),
      onConfirm: onConfirm,
      onDismiss: onDismiss
    ) {
      Text(L10n.string(exportConfirmationTitle(action)))
        .nyxTextStyleInLineBox(NyxTypography.titleLarge)
        .foregroundStyle(scheme.onSurface)
        .multilineTextAlignment(.center)
      ForEach(exportConfirmationLines(warning), id: \.self) { line in
        Text(L10n.string(line))
          .nyxTextStyleInLineBox(NyxTypography.bodyMedium)
          .foregroundStyle(scheme.onSurface.copy(alpha: WhistleDefaults.secondaryAlpha))
          .multilineTextAlignment(.center)
          .frame(maxWidth: .infinity)
      }
    }
  }
}

/// "Preparing…" while a copy for another app or a save is written (`docs/protocols/attachments.md`,
/// "On the device"): a spinner and the line on a pill of the surface. nyx-android's
/// `ExportPreparingIndicator`, spoken politely as it appears.
public struct ExportPreparingIndicator: View {
  @Environment(\.nyxTheme) private var theme

  public init() {}

  public var body: some View {
    let scheme = theme.colorScheme
    HStack(spacing: NyxDimensions.spacingSmall) {
      ProgressView()
        .progressViewStyle(.circular)
        .tint(scheme.onSurface.color)
        .frame(width: NyxDimensions.iconSizeMedium, height: NyxDimensions.iconSizeMedium)
      Text(L10n.string(.attachmentExportPreparing))
        .nyxTextStyle(NyxTypography.bodyMedium)
        .foregroundStyle(scheme.onSurface)
    }
    .padding(.horizontal, NyxDimensions.paddingLarge)
    .padding(.vertical, NyxDimensions.listItemVerticalPadding)
    .background(scheme.surface, in: Capsule())
    .overlay {
      Capsule().strokeBorder(
        scheme.onSurface.copy(alpha: WhistleDefaults.borderAlpha).color,
        lineWidth: NyxDimensions.borderWidthThin)
    }
    .accessibilityElement(children: .combine)
    .onAppear { PoliteAnnouncement.post(L10n.string(.attachmentExportPreparing)) }
  }
}

#Preview("ExportConfirmationModal") {
  ExportConfirmationModal(
    action: .openWith, warning: .officeDocument, onConfirm: {}, onDismiss: {}
  )
  .background(NyxPalette.dark.background)
  .nyxTheme()
}

#Preview("ExportPreparingIndicator") {
  ExportPreparingIndicator()
    .padding()
    .background(NyxPalette.dark.background)
    .nyxTheme()
}
