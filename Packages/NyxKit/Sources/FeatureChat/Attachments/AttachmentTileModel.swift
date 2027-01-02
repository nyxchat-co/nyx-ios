import NyxDesignSystem
import NyxL10n
import NyxProtocol
import SwiftUI

/// What one tile offers and says, without the views: its gestures, its round control and its
/// status line, decided from the item, where its voice note stands and, for a picture, whether its
/// content failed to decode.
struct AttachmentTileModel: Equatable {
  /// The tap and the long press of the picture's frame, the file's card, or the voice note's
  /// track.
  let gestures: TileGestures
  /// The round control in or beside the tile: Download, Play or Pause, or the transfer ring; nil
  /// for none.
  let control: TileControl?
  /// The line under the tile, or nil when the tile already shows where the item stands.
  let status: StatusLine?

  /// A tile's round control.
  enum TileControl: Equatable {
    /// A glass button: Download, Play or Pause.
    case button(glyph: NyxIcon, label: String, action: AttachmentAction)
    /// The ring of an upload or a download, with the stop on a download that can be stopped.
    case ring(progress: Float, cancel: AttachmentAction?)
    /// A voice note that cannot play here: the dimmed glyph, labelled "Voice message".
    case placeholder
  }

  /// The attachments protocol line under a tile; failures in the app's inline-error red.
  struct StatusLine: Equatable {
    let text: String
    let isFailure: Bool
  }

  /// The tile `item` draws. `playback` is its voice note's, when it is the one open; `failure` is
  /// why its picture did not decode, once it did not. `selects` says its message can be selected,
  /// which the long press then does; while `selecting` the row takes every touch, and the long press
  /// has no name for VoiceOver.
  static func of(
    _ item: AttachmentUi, playback: PlaybackUi? = nil, failure: AttachmentStatus? = nil,
    selects: Bool = false, selecting: Bool = false
  )
    -> AttachmentTileModel
  {
    let exportLabel = L10n.string(.chatMoreOptions)
    let selectLabel = selects && !selecting ? L10n.string(.chatMessageSelectAction) : nil
    let gestures: TileGestures
    let control: TileControl?
    var status = item.status
    switch item.kind {
    case .image:
      gestures = TileGestures(
        item: item, tap: item.actions.contains(.open) && failure == nil ? .open : nil,
        tapLabel: L10n.string(.attachmentActionOpenPhoto), exportLabel: exportLabel,
        selects: selects, selectLabel: selectLabel)
      control = failure == nil ? overlayControl(item) : nil
      status = failure ?? item.status
    case .video:
      gestures = TileGestures(
        item: item, tap: item.actions.contains(.open) ? .open : nil,
        tapLabel: L10n.string(.attachmentActionOpenVideo), exportLabel: exportLabel,
        selects: selects, selectLabel: selectLabel)
      control = overlayControl(item)
    case .voice:
      // The long press sits beside the play control, so it never also starts the note
      gestures =
        TileGestures(
          item: item, tap: nil, tapLabel: nil, exportLabel: exportLabel, selects: selects,
          selectLabel: selectLabel
        )
        .longPressOnly
      let isPlaying = playback?.isPlaying == true
      if let progress = item.progress {
        control = .ring(progress: progress, cancel: cancelDownload(item))
      } else if item.actions.contains(.play) {
        control = .button(
          glyph: isPlaying ? .playerPauseFilled : .playerPlayFilled,
          label: L10n.string(isPlaying ? .attachmentActionPause : .attachmentActionPlay),
          action: .play)
      } else if item.actions.contains(.download) {
        control = downloadButton
      } else {
        control = .placeholder
      }
    case .file:
      gestures = TileGestures(
        item: item, tap: nil, tapLabel: nil, exportLabel: exportLabel, selects: selects,
        selectLabel: selectLabel, tapExports: true)
      if let progress = item.progress {
        control = .ring(progress: progress, cancel: cancelDownload(item))
      } else if item.actions.contains(.download) {
        control = downloadButton
      } else {
        control = nil
      }
    }
    return AttachmentTileModel(
      gestures: gestures,
      control: control,
      status: status.map {
        StatusLine(
          text: L10n.string(attachmentStatusText($0, kind: item.claimedKind)),
          isFailure: attachmentStatusIsFailure($0))
      })
  }

  /// What sits over a picture while it is not simply there: the ring while bytes move, or the
  /// Download control for a remote item.
  private static func overlayControl(_ item: AttachmentUi) -> TileControl? {
    if let progress = item.progress {
      return .ring(progress: progress, cancel: cancelDownload(item))
    }
    return item.actions.contains(.download) ? downloadButton : nil
  }

  private static var downloadButton: TileControl {
    .button(glyph: .download, label: L10n.string(.attachmentActionDownload), action: .download)
  }

  /// The stop on a progress ring, when the item's download can be stopped; nil leaves the ring a
  /// gauge.
  private static func cancelDownload(_ item: AttachmentUi) -> AttachmentAction? {
    item.actions.contains(.cancelDownload) ? .cancelDownload : nil
  }
}

/// Selects the message of the tile that was pressed, given the tile's item.
typealias AttachmentSelect = @MainActor @Sendable (AttachmentUi) -> Void

/// A tile's long press.
enum TileLongPress: Equatable {
  /// Raise the item's export menu, where its message cannot be selected.
  case export
  /// Select the item's message, with the item as the one pressed.
  case select

  /// Does it: `.export` through `onAction`, `.select` through `onSelect`.
  @MainActor
  func perform(
    on item: AttachmentUi, onAction: (AttachmentUi, AttachmentAction) -> Void,
    onSelect: AttachmentSelect?
  ) {
    switch self {
    case .export: onAction(item, .export)
    case .select: onSelect?(item)
    }
  }
}

extension EnvironmentValues {
  /// Starts the selection of the message the tiles below are in, with the item as the pressed one.
  /// `SelectableMessage` sets it; nil where a message cannot be selected.
  @Entry var selectAttachment: AttachmentSelect?
  /// Messages are being picked in the chat.
  @Entry var isSelectingMessages = false
}

/// A tile's tap and long press: nyx-android's `Modifier.tileGestures`. `tap` on a tap when the item
/// offers it. The long press selects the item's message where `selects`, whatever the item offers,
/// under the name `selectLabel`; elsewhere it raises the export menu of an item that offers
/// `AttachmentAction.export`. With `tapExports`, which a file card sets since nothing opens it in
/// the app, a tap raises the menu.
struct TileGestures: Equatable {
  /// What a tap does; nil for nothing.
  let tap: AttachmentAction?
  /// What VoiceOver says the tap does.
  let tapLabel: String?
  /// What a long press does; nil for nothing.
  let longPress: TileLongPress?
  /// The long press's action name for VoiceOver.
  let longPressLabel: String?

  init(
    item: AttachmentUi, tap: AttachmentAction?, tapLabel: String?, exportLabel: String,
    selects: Bool = false, selectLabel: String? = nil, tapExports: Bool = false
  ) {
    let canExport = item.actions.contains(.export)
    if tap == nil && tapExports && canExport {
      self.tap = .export
      self.tapLabel = exportLabel
    } else {
      self.tap = tap
      self.tapLabel = tap != nil ? tapLabel : nil
    }
    if selects {
      longPress = .select
      longPressLabel = selectLabel
    } else {
      longPress = canExport ? .export : nil
      longPressLabel = canExport ? exportLabel : nil
    }
  }

  private init(
    tap: AttachmentAction?, tapLabel: String?, longPress: TileLongPress?,
    longPressLabel: String?
  ) {
    self.tap = tap
    self.tapLabel = tapLabel
    self.longPress = longPress
    self.longPressLabel = longPressLabel
  }

  /// The long press alone, for a part of a tile whose tap does nothing.
  var longPressOnly: TileGestures {
    TileGestures(tap: nil, tapLabel: nil, longPress: longPress, longPressLabel: longPressLabel)
  }
}

extension View {
  /// `gestures` on this part of a tile, by touch and for VoiceOver: the tap as its activation, the
  /// long press as a named action.
  func tileGestures(
    _ gestures: TileGestures, item: AttachmentUi,
    onAction: @escaping (AttachmentUi, AttachmentAction) -> Void,
    onSelect: AttachmentSelect? = nil
  ) -> some View {
    tileTouches(gestures, item: item, onAction: onAction, onSelect: onSelect)
      .tileAccessibility(gestures, item: item, onAction: onAction, onSelect: onSelect)
  }

  /// `gestures` by touch alone: a long press, a tap, or the long press first and the tap when the
  /// finger lifts before it. A control inside keeps its own taps.
  func tileTouches(
    _ gestures: TileGestures, item: AttachmentUi,
    onAction: @escaping (AttachmentUi, AttachmentAction) -> Void,
    onSelect: AttachmentSelect? = nil
  ) -> some View {
    let gesture: AnyGesture<Void>? =
      switch (gestures.tap, gestures.longPress) {
      case (let tap?, let longPress?):
        AnyGesture(
          LongPressGesture().exclusively(before: TapGesture()).onEnded { value in
            switch value {
            case .first: longPress.perform(on: item, onAction: onAction, onSelect: onSelect)
            case .second: onAction(item, tap)
            }
          }.map { _ in () })
      case (nil, let longPress?):
        AnyGesture(
          LongPressGesture().onEnded { _ in
            longPress.perform(on: item, onAction: onAction, onSelect: onSelect)
          }.map { _ in () })
      case (let tap?, nil):
        AnyGesture(TapGesture().onEnded { onAction(item, tap) })
      case (nil, nil):
        nil
      }
    return
      self
      .contentShape(Rectangle())
      .gesture(gesture ?? AnyGesture(TapGesture()), including: gesture == nil ? .subviews : .all)
  }

  /// `gestures` for VoiceOver alone, as `TileAccessibility` says: the tap as the element's
  /// activation, with the button trait and its label as the hint, and the long press as a named
  /// action. With no tap the element gets no activation at all.
  func tileAccessibility(
    _ gestures: TileGestures, item: AttachmentUi,
    onAction: @escaping (AttachmentUi, AttachmentAction) -> Void,
    onSelect: AttachmentSelect? = nil
  ) -> some View {
    let spoken = TileAccessibility(gestures)
    // One modifier type on both sides, so the content keeps its identity, and its state, when the
    // tap comes or goes (a download ending, a picture failing to decode)
    let activated: ModifiedContent<Self, AccessibilityAttachmentModifier> =
      if let activation = spoken.activation {
        accessibilityAction { onAction(item, activation) }
      } else {
        accessibilityAddTraits([])
      }
    return
      activated
      .accessibilityAddTraits(spoken.isButton ? .isButton : [])
      .accessibilityHint(spoken.hint ?? "")
      .accessibilityActions {
        if let named = spoken.namedAction {
          Button(named.label) {
            named.action.perform(on: item, onAction: onAction, onSelect: onSelect)
          }
        }
      }
  }
}

/// What VoiceOver offers for a tile's gestures, without the views. The tap is the element's
/// activation, with the button trait and the tap's label as the hint, only when there is a tap:
/// Android adds no click semantics where nothing happens on a tap, so a voice note's track or a
/// file card that offers no export is announced and activated as plain content. The long press is
/// a named action.
struct TileAccessibility: Equatable {
  /// A named action: what VoiceOver lists it as, and what it does.
  struct NamedAction: Equatable {
    let label: String
    let action: TileLongPress
  }

  /// What activating the element does; nil for no activation.
  let activation: AttachmentAction?
  /// What VoiceOver says the activation does; nil without one.
  let hint: String?
  /// The long press, when the tile has one with a name.
  let namedAction: NamedAction?

  /// Whether VoiceOver announces the element as a button: only when activating it does something.
  var isButton: Bool { activation != nil }

  init(_ gestures: TileGestures) {
    activation = gestures.tap
    hint = gestures.tap != nil ? gestures.tapLabel : nil
    if let longPress = gestures.longPress, let label = gestures.longPressLabel {
      namedAction = NamedAction(label: label, action: longPress)
    } else {
      namedAction = nil
    }
  }
}
