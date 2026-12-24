import NyxDomain
import SwiftUI

/// A person's or a group's avatar tile: the picture at `imageURL` when there is
/// one and it loads, else the initials of `seed` in `onContent` at 0.4 of the tile's size, all
/// in an `AvatarTile`, with a hairline inside the edge of a picture.
///
/// A `picture` a person or a group set (`AttachmentImageRef.avatar`) takes the place of the URL:
/// it is read from the database through the environment's `attachmentImageLoader`, never fetched.
///
/// The tile shows nothing while the picture loads and the initials when it fails. Android draws a
/// spinner for the first frame, before it has picked between the two, which iOS leaves out. The
/// picture loads through the environment's `RemoteImageLoading`, which the app sets to a fetcher
/// of the mediator's origin alone: a picture at any other URL is never fetched, and the initials
/// stay.
///
/// VoiceOver reads the picture by `contentDescription`, and the initials as their text, as
/// TalkBack does: Android labels only the picture.
public struct AvatarImage: View {
  @Environment(\.nyxTheme) private var theme
  let seed: String
  let imageURL: URL?
  let picture: AttachmentImageRef?
  let pictureData: Data?
  let size: CGFloat
  let cornerRadius: CGFloat
  let contentDescription: String?

  @State private var failedURL: URL?
  @State private var failedPicture: AttachmentImageRef?

  public init(
    seed: String,
    imageURL: URL? = nil,
    picture: AttachmentImageRef? = nil,
    pictureData: Data? = nil,
    size: CGFloat = NyxDimensions.avatarSizeListItem,
    cornerRadius: CGFloat = NyxDimensions.avatarCornerRadiusListItem,
    contentDescription: String? = nil
  ) {
    self.seed = seed
    self.imageURL = imageURL
    self.picture = picture
    self.pictureData = pictureData
    self.size = size
    self.cornerRadius = cornerRadius
    self.contentDescription = contentDescription
  }

  /// Whether the tile draws a picture rather than the initials.
  private var showsPhoto: Bool {
    if let pictureData, UIImage(data: pictureData) != nil { return true }
    if let picture, picture != failedPicture { return true }
    if let imageURL, imageURL != failedURL { return true }
    return false
  }

  public var body: some View {
    AvatarTile(size: size, cornerRadius: cornerRadius, hasPhoto: showsPhoto) {
      if let pictureData, let image = UIImage(data: pictureData) {
        Image(uiImage: image)
          .resizable()
          .scaledToFill()
          .frame(width: size, height: size)
          .clipped()
          .accessibilityLabel(contentDescription ?? "")
      } else if let picture, picture != failedPicture {
        AttachmentImage(
          ref: picture, label: contentDescription, onError: { _ in failedPicture = picture }
        )
        .frame(width: size, height: size)
      } else if let imageURL, imageURL != failedURL {
        RemoteImage(url: imageURL, size: size, label: contentDescription) { loaded in
          if !loaded {
            failedURL = imageURL
          }
        }
      } else {
        Text(AvatarInitials.initials(for: seed))
          .nyxTextStyle(ComponentTextStyles.avatarInitials(size: size))
          .multilineTextAlignment(.center)
      }
    }
  }
}

#Preview("AvatarImage") {
  HStack(spacing: NyxDimensions.spacingMedium) {
    AvatarImage(seed: "Ana Marić")
    AvatarImage(seed: "Bob")
    AvatarImage(
      seed: "Nyx",
      size: NyxDimensions.avatarSizeChatHeader,
      cornerRadius: NyxDimensions.avatarCornerRadiusChatHeader
    )
    AvatarImage(seed: "")
  }
  .frame(maxWidth: .infinity, maxHeight: .infinity)
  .background(NyxPalette.dark.background)
  .nyxTheme()
}
