import SwiftUI

/// Opacities of the composer's attachment controls: the attach button, the selection chips and the
/// in-app camera's chrome; and the held mic's scale.
///
/// Opacities, never colors: the hue always comes from the theme's color scheme, so the controls
/// follow the theme instead of pinning white. The values match `SettingsDefaults`, so they read as
/// the same glass the rest of the app is made of. Shared by the chat's composer and the camera.
public enum AttachmentDefaults {
  /// The attach control while the peer's app has not confirmed it can receive attachments.
  public static let disabledAlpha: Float = 0.38

  /// Fill of a selection chip, one step brighter than a plain glass surface.
  public static let chipAlpha: Float = 0.08

  /// Fill of the chip whose "Send as file" row is open: two steps brighter, so the row reads as
  /// its.
  public static let chipSelectedAlpha: Float = 0.16

  /// The chip's glyph and label, and the hint under the composer.
  public static let supportingAlpha: Float = 0.75

  /// The camera's scrim behind its controls, so they read over any scene.
  public static let cameraScrimAlpha: Float = 0.4

  /// How much the held mic grows while it records, so the finger still sees it is held.
  public static let voiceRecordingScale: CGFloat = 1.2
}

/// Shapes and opacities of the attachment tiles inside a message bubble
/// (`docs/protocols/attachments.md`, "On the device").
///
/// As in the chat's message rows, these are opacities and never colors: the hue is the bubble's
/// own content color, so a tile on the accent bubble and one on the glass bubble read as the same
/// language. The surface alphas repeat the glass values the rest of the app is made of. Shared by
/// the chat's tiles and the attachment viewer.
public enum AttachmentBubbleDefaults {
  /// A picture tile, a file card and the voice control are all cut to this corner.
  public static let tileShape = RoundedRectangle(
    cornerRadius: NyxDimensions.attachmentTileCornerRadius, style: .circular)

  /// The width of a picture tile, and of an album: the bubble's content width.
  public static let tileWidth: CGFloat =
    NyxDimensions.messageBubbleMaxWidth - NyxDimensions.messageBubblePadding * 2

  /// Each page of an album is one square of the album's width: the pages line up whatever the
  /// pictures' shapes, and each cell is cropped to fill its slot. The full picture is a tap away in
  /// the viewer. A single photo or video is not cropped: it keeps its own shape (`fitMediaSize`).
  public static let mediaFrameHeight: CGFloat = tileWidth

  /// The widest a picture or an album grows: the whole bubble when it has no padding
  /// (`edgeToEdge`), the bubble's content width otherwise.
  public static func mediaWidth(edgeToEdge: Bool) -> CGFloat {
    edgeToEdge ? NyxDimensions.messageBubbleMaxWidth : tileWidth
  }

  /// The shape a tile falls back to when the descriptor gives no usable size: a landscape photo.
  public static let defaultAspectRatio: Float = 4 / 3

  /// The one shape of an organisation's image in a whistle thread
  /// (`docs/protocols/attachments.md`): every such tile has it, whatever the image's own size, so
  /// the tile gives away nothing the image's dimensions would.
  public static let organisationImageAspectRatio: Float = defaultAspectRatio

  /// Fill under a picture before anything is decoded, and of a file card's icon tile.
  public static let placeholderAlpha: Float = 0.12

  /// Wash over a picture while a control or a line sits on it, so the glyph reads over any photo.
  public static let scrimAlpha: Float = 0.45

  /// Scrim under the time line on a picture: black at this opacity, so white text over even a pure
  /// white photo composites to 5.7:1, past the 4.5:1 small text needs. A fixed colour, never the
  /// theme's, since the photo is lit whatever the theme is.
  public static let metaScrimAlpha: Float = 0.6

  /// Fill of the round control in the middle of a tile (play, download) and of the voice play
  /// button.
  public static let controlAlpha: Float = 0.2

  /// Hairline around the voice control and the file card.
  public static let borderAlpha: Float = 0.15

  /// Track of the voice progress bar and of the transfer ring, under the moving part.
  public static let trackAlpha: Float = 0.25

  /// Secondary line on a card: size, type, time. The message rows' meta alpha.
  public static let metaAlpha: Float = 0.5

  /// A picture that could not be decoded is dimmed under its glyph.
  public static let failedPictureAlpha: Float = 0.3
}
