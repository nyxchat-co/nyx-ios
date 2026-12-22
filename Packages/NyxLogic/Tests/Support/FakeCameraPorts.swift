import CoreGraphics
import Foundation
import NyxDomain

// In-memory fakes of the in-app camera's two ports, for the screens that take the camera's use
// cases. Each records its calls in `calls` and answers with its stubs in `Stubs`, which a test
// replaces through `stub(_:)`.

// MARK: - CapturedPhotoRepository

/// An in-memory `CapturedPhotoRepository`. Unstubbed, a frame cannot be kept (nil).
public final class FakeCapturedPhotoRepository: CapturedPhotoRepository {
  /// One call to the repository, with its arguments; a kept frame by its size and rotation only.
  public enum Call: Hashable, Sendable {
    case keep(jpegBytes: Int, rotationDegrees: Int)
    case discard(sourceUri: String)
  }

  /// What each member answers.
  public struct Stubs: Sendable {
    public var keep: @Sendable (_ jpeg: Data, _ rotationDegrees: Int) async throws -> String? = {
      _, _ in nil
    }

    public init() {}
  }

  private let state = FakeState<Call, Stubs>(Stubs())

  public init() {}

  public var calls: [Call] { state.calls }

  public func stub(_ update: (inout Stubs) -> Void) { state.stub(update) }

  public func keep(jpeg: inout Data, rotationDegrees: Int) async throws -> String? {
    let frame = jpeg
    return try await state.record(
      .keep(jpegBytes: frame.count, rotationDegrees: rotationDegrees), \.keep)(
        frame, rotationDegrees)
  }

  public func discard(sourceUri: String) {
    state.record(.discard(sourceUri: sourceUri)) { _ in () }
  }
}

// MARK: - CameraVideoRepository

/// An in-memory `CameraVideoRepository`. Unstubbed, no recording can be made (nil) and a finished
/// one is gone (nil).
public final class FakeCameraVideoRepository: CameraVideoRepository {
  /// One call to the repository, with its arguments.
  public enum Call: Hashable, Sendable {
    case newRecording
    case finish(sourceUri: String)
    case discard(sourceUri: String)
  }

  /// What each member answers.
  public struct Stubs: Sendable {
    public var newRecording: @Sendable () async throws -> CameraVideoTarget? = { nil }
    public var finish: @Sendable (_ sourceUri: String) async throws -> Int64? = { _ in nil }

    public init() {}
  }

  private let state = FakeState<Call, Stubs>(Stubs())

  public init() {}

  public var calls: [Call] { state.calls }

  public func stub(_ update: (inout Stubs) -> Void) { state.stub(update) }

  public func newRecording() async throws -> CameraVideoTarget? {
    try await state.record(.newRecording, \.newRecording)()
  }

  public func finish(sourceUri: String) async throws -> Int64? {
    try await state.record(.finish(sourceUri: sourceUri), \.finish)(sourceUri)
  }

  public func discard(sourceUri: String) {
    state.record(.discard(sourceUri: sourceUri)) { _ in () }
  }
}

// MARK: - PhotoEditorRepository

/// An in-memory `PhotoEditorRepository`. Unstubbed, no photo can be opened and none written (nil).
public final class FakePhotoEditorRepository: PhotoEditorRepository {
  /// One call to the repository, with its arguments.
  public enum Call: Hashable, Sendable {
    case open(sourceUri: String)
    case encode(width: Int, height: Int)
  }

  /// What each member answers.
  public struct Stubs: Sendable {
    public var open: @Sendable (_ sourceUri: String) async -> CGImage? = { _ in nil }
    public var encode: @Sendable (_ edited: CGImage) async -> Data? = { _ in nil }

    public init() {}
  }

  private let state = FakeState<Call, Stubs>(Stubs())

  public init() {}

  public var calls: [Call] { state.calls }

  public func stub(_ update: (inout Stubs) -> Void) { state.stub(update) }

  public func open(sourceUri: String) async -> CGImage? {
    await state.record(.open(sourceUri: sourceUri), \.open)(sourceUri)
  }

  public func encode(_ edited: CGImage) async -> Data? {
    await state.record(.encode(width: edited.width, height: edited.height), \.encode)(edited)
  }
}
