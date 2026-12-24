import NyxDomain
import SwiftUI

/// A person's or a group's avatar tile: the picture at `imageURL` when there is one and it loads,
/// else the initials of `name` in white at 0.4 of the tile's size, on a gradient of the palette.
///
/// The gradient comes from `seed` alone: the id of the chat or of the group, never the name (a
/// rename would recolour it and a stranger with the same name would match) and never a DID. See
/// `AvatarGradient`. While a picture loads the tile shows the gradient with no initials; the
/// hairline of a picture comes with the picture. Initials draw no hairline.
///
/// A `picture` a person or a group set (`AttachmentImageRef.avatar`) takes the place of the URL:
/// it is read from the database through the environment's `attachmentImageLoader`, never fetched.
///
/// The initials show when the picture fails. The picture loads through the environment's
/// `RemoteImageLoading`, which the app sets to a fetcher of the mediator's origin alone: a
/// picture at any other URL is never fetched, and the initials stay.
///
/// VoiceOver reads the picture by `contentDescription`, and the initials as their text, as
/// TalkBack does: Android labels only the picture.
public struct AvatarImage: View {
  let name: String
  let seed: String
  let imageURL: URL?
  let picture: AttachmentImageRef?
  let pictureData: Data?
  let size: CGFloat
  let cornerRadius: CGFloat
  let contentDescription: String?

  @State private var failedURL: URL?
  @State private var failedPicture: AttachmentImageRef?
  @State private var loadedURL: URL?
  @State private var loadedPicture: AttachmentImageRef?

  public init(
    name: String,
    seed: String,
    imageURL: URL? = nil,
    picture: AttachmentImageRef? = nil,
    pictureData: Data? = nil,
    size: CGFloat = NyxDimensions.avatarSizeListItem,
    cornerRadius: CGFloat = NyxDimensions.avatarCornerRadiusListItem,
    contentDescription: String? = nil
  ) {
    self.name = name
    self.seed = seed
    self.imageURL = imageURL
    self.picture = picture
    self.pictureData = pictureData
    self.size = size
    self.cornerRadius = cornerRadius
    self.contentDescription = contentDescription
  }

  /// Whether the tile has a picture that is on screen.
  private var photoLoaded: Bool {
    if let pictureData, UIImage(data: pictureData) != nil { return true }
    if let picture, picture != failedPicture { return loadedPicture == picture }
    if let imageURL, imageURL != failedURL { return loadedURL == imageURL }
    return false
  }

  public var body: some View {
    AvatarTile(
      size: size, cornerRadius: cornerRadius, hasPhoto: photoLoaded,
      gradient: AvatarGradient(seed: seed)
    ) {
      if let pictureData, let image = UIImage(data: pictureData) {
        Image(uiImage: image)
          .resizable()
          .scaledToFill()
          .frame(width: size, height: size)
          .clipped()
          .accessibilityLabel(contentDescription ?? "")
      } else if let picture, picture != failedPicture {
        AttachmentImage(
          ref: picture, label: contentDescription,
          onSuccess: { loadedPicture = picture },
          onError: { _ in failedPicture = picture }
        )
        .frame(width: size, height: size)
      } else if let imageURL, imageURL != failedURL {
        RemoteImage(url: imageURL, size: size, label: contentDescription) { loaded in
          if loaded {
            loadedURL = imageURL
          } else {
            failedURL = imageURL
          }
        }
      } else {
        Text(AvatarInitials.initials(for: name))
          .nyxTextStyle(ComponentTextStyles.avatarInitials(size: size))
          .multilineTextAlignment(.center)
      }
    }
  }
}

#Preview("AvatarImage") {
  HStack(spacing: NyxDimensions.spacingMedium) {
    AvatarImage(name: "Ana Marić", seed: "chat-1")
    AvatarImage(name: "Bob", seed: "chat-2")
    AvatarImage(
      name: "Nyx",
      seed: "chat-3",
      size: NyxDimensions.avatarSizeChatHeader,
      cornerRadius: NyxDimensions.avatarCornerRadiusChatHeader
    )
    AvatarImage(name: "", seed: "chat-4")
  }
  .frame(maxWidth: .infinity, maxHeight: .infinity)
  .background(NyxPalette.dark.background)
  .nyxTheme()
}
