import NyxDesignSystem
import NyxDomain
import NyxL10n
import NyxProtocol
import SwiftUI

/// What the composer holds to send (`docs/protocols/attachments.md`, "On the device" step 1), above
/// the text field: nyx-android's `AttachmentSelectionStrip`. One chip per item, with the item's
/// kind as its glyph, its name as the provider gives it (or what it is, for what the camera made
/// and a pick the provider does not name), its size, and a remove button that names the item too,
/// so several picked files read apart.
///
/// "Send as file" is a choice per photo: tapping a picked photo's chip opens its own toggle
/// row under the strip, and the chip's glyph becomes a file's while the choice is on. The row goes
/// with the chip when the item is removed. A camera photo offers no such choice: the frame is the
/// metadata-free picture the camera produced, with no original to keep. The chips show a glyph, not
/// a thumbnail: a pick is decoded only by the preparer, behind its caps. The caller supplies
/// the surface the strip sits on; this is layout only.
///
/// A photo that goes as a picture has an edit button beside its remove button (`onEdit`, A13): it
/// opens the editor for that item. A photo sent as a file, a video, a document and a voice note
/// have none, and neither has any item where `onEdit` is nil. The chip's own tap stays what it was,
/// the "Send as file" row, so the button is a control of its own.
///
/// "View once" (`viewOnceOffered`) is a row of its own under the strip, with a switch (`viewOnce`,
/// flipped through `onViewOnceChange`): one photo or video with no text goes as a one-look item. It
/// shows while the switch is on, whatever else is held.
///
/// A recorded voice note (`voiceNote` "Voice") goes alone, so it comes with no other item:
/// its chip says "Voice message" and its length, and its remove button discards it
/// (`onRemoveVoiceNote`).
///
/// In a whistle thread no chip offers "Send as file" (`offersSendAsFile` false: every photo there
/// is re-encoded), and `warning`, the voice warning of the attachments protocol, stands under a
/// held voice note's chip for as long as the composer holds it.
///
/// A voice note is one short row, not a strip: the chip and the warning each take their own
/// `surface`, so the caller puts no balloon around them, and a warning that wraps does not turn
/// into one. The remove button leads the chip, where the messengers put it.
///
/// A held voice note plays before it is sent when `onVoicePlay` is given: its chip becomes a
/// player row with the play control, the waveform as a seekable track, the time and, once it is
/// open, the speed chip, the same pieces as a sent note's bubble. `voicePlayback` is the chat's
/// one player's state, already narrowed to this note; `onVoiceSeek` takes a tap or a drag on the
/// track as a fraction of the note's length, and `onVoiceSpeedCycle` a tap on the speed chip. With
/// no `onVoicePlay` the chip stays a label.
///
/// `surface` is the glass a voice note's chip and its warning stand on, given the shape to clip
/// to; the caller owns the blur, so the default draws none.
struct AttachmentSelectionStrip: View {
  let items: [PendingAttachment]
  let onRemove: (PendingAttachment) -> Void
  let onSendAsFileChange: (PendingAttachment, Bool) -> Void
  var onEdit: ((PendingAttachment) -> Void)?
  var voiceNote: PendingVoiceNote?
  var onRemoveVoiceNote: () -> Void = {}
  var voicePlayback: PlaybackUi?
  var onVoicePlay: (() -> Void)?
  var onVoiceSeek: (Float) -> Void = { _ in }
  var onVoiceSpeedCycle: () -> Void = {}
  var offersSendAsFile = true
  var viewOnceOffered = false
  var viewOnce = false
  var onViewOnceChange: (Bool) -> Void = { _ in }
  var warning: String?
  var surface: (AnyView, AnyShape) -> AnyView = { chip, _ in chip }

  /// The chip whose "Send as file" row is open, by source; it closes with the item.
  @State private var openSourceUri: String?

  @Environment(\.nyxTheme) private var theme

  var body: some View {
    let model = SelectionStripModel(
      items: items, voiceNote: voiceNote, offersSendAsFile: offersSendAsFile,
      openSourceUri: openSourceUri, playsVoiceNote: onVoicePlay != nil,
      offersEdit: onEdit != nil)
    let onBackground = theme.colorScheme.onBackground

    VStack(alignment: .leading, spacing: 0) {
      ScrollView(.horizontal, showsIndicators: false) {
        HStack(spacing: NyxDimensions.spacingSmall) {
          if let voiceNote, let onVoicePlay {
            surface(
              AnyView(
                VoiceNotePlayer(
                  note: voiceNote, playback: voicePlayback, onPlay: onVoicePlay,
                  onSeek: onVoiceSeek, onSpeedCycle: onVoiceSpeedCycle,
                  onRemove: onRemoveVoiceNote)),
              AnyShape(Self.playerShape))
          }
          ForEach(model.chips, id: \.key) { chip in
            surfaced(
              chip,
              SelectionChip(
                chip: chip,
                onClick: chip.isTappable
                  ? {
                    openSourceUri = SelectionStripModel.openAfterTap(chip.key, open: openSourceUri)
                  }
                  : nil,
                onEdit: chip.isEditable ? chip.item.map { item in { onEdit?(item) } } : nil,
                onRemove: {
                  if let item = chip.item { onRemove(item) } else { onRemoveVoiceNote() }
                }))
          }
        }
        .padding(.horizontal, NyxDimensions.paddingSmall)
      }

      if let open = model.open, let row = model.sendAsFileRow {
        SettingsToggleRow(
          label: row.label,
          checked: row.checked,
          onCheckedChange: { onSendAsFileChange(open, $0) },
          onToggleLabel: row.onToggleLabel,
          toggleStateDescription: row.stateDescription,
          supportingText: row.supportingText)
      }

      if viewOnceOffered {
        SettingsToggleRow(
          label: L10n.string(.viewOnceToggleLabel),
          checked: viewOnce,
          onCheckedChange: onViewOnceChange,
          onToggleLabel: L10n.string(.viewOnceToggleLabel),
          toggleStateDescription: L10n.string(viewOnce ? .viewOnceToggleOn : .viewOnceToggleOff),
          supportingText: L10n.string(.viewOnceToggleSupporting))
      }

      if let warning {
        surface(
          AnyView(
            Text(warning)
              .nyxTextStyle(NyxTypography.bodySmall)
              .foregroundStyle(onBackground.copy(alpha: AttachmentDefaults.supportingAlpha))
              .padding(.horizontal, NyxDimensions.paddingMedium)
              .padding(.vertical, NyxDimensions.paddingSmall)),
          AnyShape(RoundedRectangle(cornerRadius: NyxDimensions.cornerRadiusXLarge))
        )
        .padding(.horizontal, NyxDimensions.paddingSmall)
        .padding(.vertical, NyxDimensions.spacingXSmall)
      }
    }
    .frame(maxWidth: .infinity, alignment: .leading)
  }

  /// The player row's corner: `VOICE_PLAYER_SHAPE`.
  static let playerShape = RoundedRectangle(cornerRadius: NyxDimensions.cornerRadiusXLarge)

  /// `chip` on its own surface when it is the voice note's label, which stands on glass as a
  /// capsule; a pick's chip takes none.
  private func surfaced(_ chip: SelectionStripModel.Chip, _ view: SelectionChip) -> some View {
    Group {
      if chip.item == nil {
        surface(AnyView(view), AnyShape(Capsule()))
      } else {
        AnyView(view)
      }
    }
  }
}

/// What the strip draws for its items, its voice note and the chip that is open, without the
/// views: the chips in order and the "Send as file" row of the open one.
struct SelectionStripModel {
  /// The voice note's chip in the strip's list, ahead of any pick: `VOICE_NOTE_KEY`.
  static let voiceNoteKey = "voice-note"

  /// One chip, as it is drawn.
  struct Chip: Hashable {
    /// The item's source, or `voiceNoteKey`.
    let key: String
    /// The item the remove button removes; nil for the voice note's chip.
    let item: PendingAttachment?
    let glyph: StripGlyph
    /// What the glyph says to VoiceOver, where the label does not already say it.
    let iconDescription: String?
    let label: String
    let sizeText: String?
    /// Whether this chip's "Send as file" row is open.
    let isOpen: Bool
    /// Whether a tap opens or closes the chip's "Send as file" row.
    let isTappable: Bool
    /// Whether the chip has an edit button: a photo that goes as a picture.
    let isEditable: Bool
    /// The remove button's spoken label, naming the chip.
    let removeLabel: String
  }

  /// The open chip's "Send as file" row.
  struct SendAsFileRow: Hashable {
    let label: String
    let checked: Bool
    let onToggleLabel: String
    let stateDescription: String
    let supportingText: String
  }

  let chips: [Chip]
  /// The item whose "Send as file" row is open, if it still offers one.
  let open: PendingAttachment?

  /// `playsVoiceNote`: the voice note is drawn as a player, so it has no chip here.
  init(
    items: [PendingAttachment], voiceNote: PendingVoiceNote?, offersSendAsFile: Bool,
    openSourceUri: String?, playsVoiceNote: Bool = false, offersEdit: Bool = false
  ) {
    let open = items.first {
      $0.sourceUri == openSourceUri && offersSendAsFile && $0.offersSendAsFile
    }
    var chips: [Chip] = []
    if let voiceNote, !playsVoiceNote {
      let label = L10n.string(.attachmentStripVoice, formatPlaybackTime(voiceNote.durationMs))
      chips.append(
        Chip(
          key: Self.voiceNoteKey, item: nil, glyph: .chat(.microphone), iconDescription: nil,
          label: label, sizeText: nil, isOpen: false, isTappable: false, isEditable: false,
          removeLabel: L10n.string(.contentDescAttachmentRemove, label)))
    }
    for item in items {
      let kindLabel = L10n.string(Self.labelKey(item))
      let label = Self.label(item)
      chips.append(
        Chip(
          key: item.sourceUri,
          item: item,
          glyph: Self.glyph(item),
          // The glyph says what the item is sent as, where the label does not already: a photo
          // going as a file, or a pick the label names by its file name
          iconDescription: item.sendAsFile
            ? L10n.string(.attachmentStripFile) : (label != kindLabel ? kindLabel : nil),
          label: label,
          sizeText: item.size.map { formatShortFileSize($0) },
          isOpen: item.sourceUri == open?.sourceUri,
          isTappable: offersSendAsFile && item.offersSendAsFile,
          isEditable: offersEdit && item.kind == .image && !item.sendAsFile,
          removeLabel: L10n.string(.contentDescAttachmentRemove, label)))
    }
    self.chips = chips
    self.open = open
  }

  /// The open chip's row: "Send <name> as file", on or off.
  var sendAsFileRow: SendAsFileRow? {
    guard let open else { return nil }
    return SendAsFileRow(
      label: L10n.string(.attachmentSendAsFileItem, Self.label(open)),
      checked: open.sendAsFile,
      onToggleLabel: L10n.string(.attachmentSendAsFile),
      stateDescription: L10n.string(
        open.sendAsFile ? .attachmentSendAsFileStateOn : .attachmentSendAsFileStateOff),
      supportingText: L10n.string(.attachmentSendAsFileSupporting))
  }

  /// The chip open after a tap on the chip `key`: that one, or none when it was the open one.
  static func openAfterTap(_ key: String, open: String?) -> String? {
    open == key ? nil : key
  }

  /// The chip's label: the provider's name for a pick, or what the item is when it has none.
  static func label(_ item: PendingAttachment) -> String {
    if let name = item.displayName, !KotlinText.isBlank(name) { return name }
    return L10n.string(labelKey(item))
  }

  /// What the item is, by its origin and kind, for an item with no name of its own.
  static func labelKey(_ item: PendingAttachment) -> L10nKey {
    if item.origin == .camera && item.kind == .video { return .attachmentStripCameraVideo }
    if item.origin == .camera { return .attachmentStripCameraPhoto }
    return switch item.kind {
    case .image: .attachmentStripPhoto
    case .video: .attachmentStripVideo
    default: .attachmentStripFile
    }
  }

  /// The glyph for what the item is sent as: a photo sent as a file shows the file's.
  static func glyph(_ item: PendingAttachment) -> StripGlyph {
    if item.sendAsFile || item.kind == .file { return .chat(.fileDescription) }
    if item.origin == .camera && item.kind == .video { return .chat(.video) }
    if item.origin == .camera { return .material(.camera) }
    return item.kind == .video ? .chat(.movie) : .chat(.photo)
  }
}

/// A chip's glyph: one of the chat's own, or a design system icon.
enum StripGlyph: Hashable {
  case chat(NyxIcon)
  case material(NyxIcon)
}

/// One pending item: its glyph, its label and size, and a remove button that names it. At least as
/// tall as a touch target, so the remove button needs no minimum forced on top of it, and taller
/// when large text needs the room. With `onClick` the chip opens its "Send as file" row, and says
/// so when tapped.
private struct SelectionChip: View {
  let chip: SelectionStripModel.Chip
  let onClick: (() -> Void)?
  let onEdit: (() -> Void)?
  let onRemove: () -> Void

  @Environment(\.nyxTheme) private var theme

  var body: some View {
    let onBackground = theme.colorScheme.onBackground
    let supporting = onBackground.copy(alpha: AttachmentDefaults.supportingAlpha)

    HStack(spacing: NyxDimensions.spacingSmall) {
      chipContent(supporting: supporting, onBackground: onBackground)

      if let onEdit {
        StripEditButton(label: L10n.string(.editorEditItem, chip.label), onEdit: onEdit)
      }

      StripRemoveButton(label: chip.removeLabel, onRemove: onRemove)
    }
    .padding(.leading, NyxDimensions.paddingMedium)
    .frame(minHeight: NyxDimensions.minTouchTarget)
    .background(
      onBackground.copy(
        alpha: chip.isOpen ? AttachmentDefaults.chipSelectedAlpha : AttachmentDefaults.chipAlpha),
      in: Capsule()
    )
    .clipShape(Capsule())
  }

  @ViewBuilder
  private func chipContent(supporting: NyxColor, onBackground: NyxColor) -> some View {
    let content = HStack(spacing: NyxDimensions.spacingSmall) {
      glyphView
        .foregroundStyle(supporting)
      VStack(alignment: .leading, spacing: 0) {
        Text(chip.label)
          .nyxTextStyle(NyxTypography.bodyMedium)
          .foregroundStyle(onBackground)
          .lineLimit(1)
          .truncationMode(.tail)
        if let sizeText = chip.sizeText {
          Text(sizeText)
            .nyxTextStyle(NyxTypography.bodySmall)
            .foregroundStyle(supporting)
            .lineLimit(1)
        }
      }
      .frame(maxWidth: NyxDimensions.attachmentChipLabelMaxWidth, alignment: .leading)
      .fixedSize(horizontal: true, vertical: false)
    }
    if let onClick {
      Button(action: onClick) {
        content
          .frame(minHeight: NyxDimensions.minTouchTarget)
          .contentShape(Rectangle())
      }
      .buttonStyle(NyxPressStyle())
      .accessibilityElement(children: .combine)
      .accessibilityAddTraits(chip.isOpen ? [.isButton, .isSelected] : .isButton)
      .accessibilityHint(L10n.string(.attachmentSendAsFile))
    } else {
      content
        .accessibilityElement(children: .combine)
    }
  }

  @ViewBuilder
  private var glyphView: some View {
    switch chip.glyph {
    case .chat(let glyph):
      NyxIconView(icon: glyph, size: NyxDimensions.iconSizeSmall, label: chip.iconDescription)
    case .material(let icon):
      NyxIconView(icon: icon, size: NyxDimensions.iconSizeSmall, label: chip.iconDescription)
    }
  }
}

/// The chip's edit button: it opens the photo in the editor.
private struct StripEditButton: View {
  let label: String
  let onEdit: () -> Void

  @Environment(\.nyxTheme) private var theme

  var body: some View {
    Button(action: onEdit) {
      NyxIconView(icon: .pencil, size: NyxDimensions.iconSizeSmall, label: label)
        .foregroundStyle(
          theme.colorScheme.onBackground.copy(alpha: AttachmentDefaults.supportingAlpha)
        )
        .frame(width: NyxDimensions.minTouchTarget, height: NyxDimensions.minTouchTarget)
        .contentShape(Rectangle())
    }
    .buttonStyle(NyxPressStyle())
  }
}

/// The chip's remove button, named for the item so several read apart.
private struct StripRemoveButton: View {
  let label: String
  let onRemove: () -> Void

  @Environment(\.nyxTheme) private var theme

  var body: some View {
    Button(action: onRemove) {
      NyxIconView(icon: .x, size: NyxDimensions.iconSizeSmall, label: label)
        .foregroundStyle(
          theme.colorScheme.onBackground.copy(alpha: AttachmentDefaults.supportingAlpha)
        )
        .frame(width: NyxDimensions.minTouchTarget, height: NyxDimensions.minTouchTarget)
        .contentShape(Rectangle())
    }
    .buttonStyle(NyxPressStyle())
  }
}

/// The held voice note as a player: remove, play or pause, the waveform that seeks, the time and
/// the speed chip. It follows the sent note's bubble (`AttachmentItems`): a tap or a drag on the
/// track seeks, while a finger is down the time follows it and the note moves when it lifts, and
/// the time is in media time whatever the speed. A screen reader gets the track as an adjustable
/// control whose state is the position, and the control as Play or Pause. nyx-android's
/// `VoiceNotePlayer`.
private struct VoiceNotePlayer: View {
  let note: PendingVoiceNote
  let playback: PlaybackUi?
  let onPlay: () -> Void
  let onSeek: (Float) -> Void
  let onSpeedCycle: () -> Void
  let onRemove: () -> Void

  /// Where a finger holds the track, until it lifts; the played position is the player's again
  /// then.
  @State private var dragFraction: Float?
  @Environment(\.nyxTheme) private var theme
  @Environment(\.locale) private var locale

  var body: some View {
    let content = theme.colorScheme.onBackground
    let model = PendingVoiceNotePlayerModel(
      note: note, playback: playback, dragFraction: dragFraction, locale: locale)
    let readout = model.readout

    HStack(spacing: NyxDimensions.spacingSmall) {
      StripRemoveButton(label: model.removeLabel, onRemove: onRemove)
      TileControlButton(
        glyph: readout.isPlaying ? .playerPauseFilled : .playerPlayFilled, label: model.playLabel,
        onBubble: content,
        action: onPlay)
      VStack(alignment: .leading, spacing: NyxDimensions.spacingXSmall) {
        SeekTrack(
          fraction: readout.fraction, enabled: model.seekEnabled,
          description: L10n.string(.attachmentContentDescVoicePosition),
          // Not re-announced with every tick while it plays
          stateText: readout.stateText,
          onPreview: { dragFraction = $0 }, onSeek: onSeek, onLongPress: nil
        ) {
          if let waveform = note.waveform {
            WaveformBars(levels: waveform, progress: readout.fraction, onBubble: content)
          } else {
            VoiceTrack(progress: readout.fraction, onBubble: content)
          }
        }
        Text(readout.timeText)
          .nyxTextStyle(NyxTypography.bodySmall)
          .foregroundStyle(content.copy(alpha: AttachmentDefaults.supportingAlpha))
      }
      .frame(maxWidth: .infinity, alignment: .leading)
      .padding(.vertical, NyxDimensions.spacingSmall)
      // A note that was never played shows no speed, as in the bubble; the end padding keeps the
      // track off the edge
      if let chip = model.speedChip {
        SpeedChip(model: chip, onBubble: content, onClick: onSpeedCycle)
      }
      Spacer().frame(width: NyxDimensions.spacingSmall)
    }
    .frame(minHeight: NyxDimensions.minTouchTarget)
    .background(
      content.copy(alpha: AttachmentDefaults.chipAlpha), in: AttachmentSelectionStrip.playerShape
    )
    .clipShape(AttachmentSelectionStrip.playerShape)
    // Its own width: the track needs a bound to fill, and a row of one is no wider than the strip
    .containerRelativeFrame(.horizontal) { width, _ in
      PendingVoiceNotePlayerModel.playerWidth(in: width)
    }
    .onChange(of: note.id) { dragFraction = nil }
  }
}

#Preview("AttachmentSelectionStrip") {
  AttachmentSelectionStrip(
    items: [
      PendingAttachment(
        sourceUri: "1", kind: .image, origin: .photoPicker, displayName: "IMG_0001.jpg",
        size: 1_200_000),
      PendingAttachment(
        sourceUri: "2", kind: .file, origin: .document, displayName: "contract.pdf", size: 184_000),
      PendingAttachment(sourceUri: "3", kind: .image, origin: .camera),
    ],
    onRemove: { _ in }, onSendAsFileChange: { _, _ in }
  )
  .background(NyxPalette.dark.background.color)
  .nyxTheme()
}
