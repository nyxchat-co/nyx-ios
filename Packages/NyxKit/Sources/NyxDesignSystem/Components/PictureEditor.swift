import NyxDomain
import NyxL10n
import PhotosUI
import SwiftUI

/// A picture that can be changed: a tap picks another, and the button under one that may be taken
/// off takes it away.
public struct PictureEditor: View {
  private let name: String
  private let seed: String
  private let imageURL: URL?
  private let picture: AttachmentImageRef?
  private let pictureData: Data?
  private let contentDescription: String?
  private let canRemove: Bool
  private let isMaking: Bool
  private let onLoading: () -> Void
  private let onLoadFailed: () -> Void
  private let onChosen: (Data) -> Void
  private let onRemoved: () -> Void

  @State private var isPicking = false
  @State private var photo: PhotosPickerItem?

  public init(
    name: String, seed: String, imageURL: URL? = nil, picture: AttachmentImageRef?,
    pictureData: Data? = nil, contentDescription: String? = nil, canRemove: Bool, isMaking: Bool,
    onLoading: @escaping () -> Void, onLoadFailed: @escaping () -> Void,
    onChosen: @escaping (Data) -> Void, onRemoved: @escaping () -> Void
  ) {
    self.name = name
    self.seed = seed
    self.imageURL = imageURL
    self.picture = picture
    self.pictureData = pictureData
    self.contentDescription = contentDescription
    self.canRemove = canRemove
    self.isMaking = isMaking
    self.onLoading = onLoading
    self.onLoadFailed = onLoadFailed
    self.onChosen = onChosen
    self.onRemoved = onRemoved
  }

  public var body: some View {
    VStack(spacing: NyxDimensions.spacingMedium) {
      Button {
        isPicking = true
      } label: {
        AvatarImage(
          name: name,
          seed: seed,
          imageURL: imageURL,
          picture: picture,
          pictureData: pictureData,
          size: NyxDimensions.avatarSizeLarge,
          contentDescription: contentDescription
        )
        .opacity(isMaking ? 0.5 : 1)
      }
      .buttonStyle(NyxPressStyle())
      .accessibilityLabel(L10n.string(.settingsProfileChangePicture))

      if canRemove {
        FlatButton(L10n.string(.settingsProfileRemovePicture), size: .small, action: onRemoved)
      }
    }
    .frame(maxWidth: .infinity)
    .padding(.horizontal, .ui(24))
    .photosPicker(isPresented: $isPicking, selection: $photo, matching: .images)
    .onChange(of: photo) { _, item in
      guard let item else { return }
      photo = nil
      onLoading()
      Task {
        guard let bytes = try? await item.loadTransferable(type: Data.self) else {
          return onLoadFailed()
        }
        onChosen(bytes)
      }
    }
  }
}
