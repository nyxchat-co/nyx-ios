import NyxTestSupport
import Testing

@testable import FeatureCamera

/// The in-app camera's microphone (`docs/protocols/attachments.md`, "On the device"): the line that
/// says a video records without sound follows the grant as read when the screen is active again, so
/// a grant given in Settings hides it, and follows the recording under way, so a grant given while
/// a silent recording runs does not. nyx-android's `MicrophoneAccessTest`, case for case; its
/// Robolectric host, which pauses and resumes the screen, is the camera screen's model here, whose
/// `onSceneActive()` is the resume.
@MainActor
@Suite(.timeLimit(.minutes(1)))
struct MicrophoneAccessTests {
  @Test("should say nothing about sound before the microphone was refused")
  func silentBeforeRefusal() {
    #expect(!MicrophoneAccess(granted: false).recordsWithoutSound)
    #expect(!MicrophoneAccess(granted: true).recordsWithoutSound)
  }

  @Test("should say a video records without sound once the microphone is refused")
  func saysWithoutSoundOnRefusal() {
    let access = MicrophoneAccess(granted: false)

    access.onPermissionResult(false)

    #expect(access.recordsWithoutSound)
  }

  @Test(
    "should record with sound and say nothing once the grant is read granted as the recording starts"
  )
  func recordsWithSoundOnceGranted() {
    let access = MicrophoneAccess(granted: false)
    access.onPermissionResult(false)

    #expect(access.onRecordingStart(grantedNow: true))

    #expect(!access.recordsWithoutSound)
  }

  @Test(
    "should keep saying a silent recording has no sound when the microphone is granted meanwhile")
  func keepsSilentRecordingSilent() {
    let access = MicrophoneAccess(granted: false)
    access.onPermissionResult(false)
    #expect(!access.onRecordingStart(grantedNow: false))

    access.onPermissionResult(true)
    #expect(access.recordsWithoutSound)

    access.onRecordingEnd()
    #expect(!access.recordsWithoutSound)
  }

  @Test(
    "should hide the line once the microphone is granted outside the app and the screen resumes")
  func hidesLineAfterGrantInSettings() async {
    let microphone = FakeMicrophonePermission(isGranted: false, answer: false)
    let fixture = CameraFixture(microphone: microphone)
    let model = await fixture.inVideoMode()
    #expect(model.recordsWithoutSound)

    microphone.isGranted = true
    model.onSceneActive()

    #expect(!model.recordsWithoutSound)
    #expect(model.microphone.granted)
  }
}
