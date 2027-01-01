import NyxDomain
import SwiftUI

/// The icons of the app, Tabler Icons 3 (MIT licence, (c) 2020-2024 Paweł Kuna), each as the path
/// data of its 24 by 24 viewport. An outline icon is stroked 1.25 points wide with round caps and
/// joins at every size it is drawn at; a filled icon is filled.
public enum NyxIcon: String, CaseIterable, Sendable {
  case alertCircle
  case alertTriangle
  case archive
  case arrowBackUp
  case arrowNarrowDown
  case arrowNarrowRight
  case backspace
  case bluetooth
  case bell
  case bellSchool
  case bellSchoolOff
  case bookmark
  case brush
  case calendarMonth
  case camera
  case cameraRotate
  case check
  case chevronDown
  case chevronLeft
  case chevronRight
  case chevronUp
  case circleMinus
  case clock
  case copy
  case crop
  case database
  case deviceFloppy
  case deviceLaptop
  case dotsVertical
  case download
  case droplet
  case exclamationMark
  case externalLink
  case eye
  case eyeOff
  case faceId
  case fileDescription
  case fingerprint
  case headphones
  case infoCircle
  case link
  case lock
  case lockOpen
  case logout
  case mask
  case messageCircle
  case messageCircleCheck
  case messageCirclePlus
  case messageCircleUnread
  case messagesOff
  case microphone
  case movie
  case paperclip
  case pencil
  case phone
  case phoneIncoming
  case phoneOff
  case phoneOutgoing
  case phoneX
  case photo
  case photoOff
  case pin
  case pinnedOff
  case plus
  case refresh
  case rotateClockwise
  case rosetteDiscountCheck
  case search
  case send
  case settings
  case share
  case sun
  case trash
  case user
  case userCheck
  case userMinus
  case userPlus
  case users
  case video
  case videoOff
  case volume2
  case volumeOff
  case x
  case bellSchoolFilled
  case circleCheckFilled
  case messageCircleFilled
  case phoneFilled
  case maskFilled
  case microphoneOffFilled
  case playerPauseFilled
  case playerPlayFilled
  case playerStopFilled
  case settingsFilled
  case userFilled
  case videoFilled
  case volume2Filled

  public enum Style: Sendable {
    case outline
    case filled
    /// Filled in its body, with the strokes of `strokePathData` over it.
    case filledWithStroke
  }

  /// The side of the square viewport `pathData` is drawn in.
  static let viewport = CGSize(width: 24, height: 24)
  /// The width of an outline icon's stroke on screen, whatever size the icon is drawn at.
  static let strokeWidth: CGFloat = 1.25

  var style: Style {
    switch self {
    case .bellSchoolFilled, .microphoneOffFilled, .volume2Filled:
      .filledWithStroke
    case .circleCheckFilled, .maskFilled, .messageCircleFilled,
      .phoneFilled, .playerPauseFilled, .playerPlayFilled, .playerStopFilled,
      .settingsFilled, .userFilled, .videoFilled:
      .filled
    default:
      .outline
    }
  }

  /// Whether the icon points in a reading direction, so it turns around in a right-to-left layout.
  var isAutoMirrored: Bool {
    switch self {
    case .arrowBackUp, .arrowNarrowRight, .backspace, .chevronLeft,
      .chevronRight, .externalLink, .logout, .messageCircle, .messageCircleUnread,
      .send, .volume2, .volume2Filled, .volumeOff:
      true
    default:
      false
    }
  }

  /// The SVG path data of the icon.
  var pathData: String {
    switch self {
    case .alertCircle:
      "M3 12a9 9 0 1 0 18 0a9 9 0 0 0 -18 0 M12 8v4 M12 16h.01"
    case .alertTriangle:
      "M12 9v4 M10.363 3.591l-8.106 13.534a1.914 1.914 0 0 0 1.636 2.871h16.214a1.914 1.914 0 0 0 1.636 -2.87l-8.106 -13.536a1.914 1.914 0 0 0 -3.274 0 M12 16h.01"
    case .archive:
      "M3 6a2 2 0 0 1 2 -2h14a2 2 0 0 1 2 2a2 2 0 0 1 -2 2h-14a2 2 0 0 1 -2 -2 M5 8v10a2 2 0 0 0 2 2h10a2 2 0 0 0 2 -2v-10 M10 12h4"
    case .arrowBackUp:
      "M9 14l-4 -4l4 -4 M5 10h11a4 4 0 1 1 0 8h-1"
    case .arrowNarrowDown:
      "M12 5l0 14 M16 15l-4 4 M8 15l4 4"
    case .arrowNarrowRight:
      "M5 12l14 0 M15 16l4 -4 M15 8l4 4"
    case .backspace:
      "M20 6a1 1 0 0 1 1 1v10a1 1 0 0 1 -1 1h-11l-5 -5a1.5 1.5 0 0 1 0 -2l5 -5l11 0 M12 10l4 4m0 -4l-4 4"
    case .bluetooth:
      "M7 8l10 8l-5 4v-16l5 4l-10 8"
    case .bell:
      "M10 5a2 2 0 1 1 4 0a7 7 0 0 1 4 6v3a4 4 0 0 0 2 3h-16a4 4 0 0 0 2 -3v-3a7 7 0 0 1 4 -6 M9 17v1a3 3 0 0 0 6 0v-1"
    case .bellSchool:
      "M4 10a6 6 0 1 0 12 0a6 6 0 1 0 -12 0 M13.5 15h.5a2 2 0 0 1 2 2v1a2 2 0 0 1 -2 2h-8a2 2 0 0 1 -2 -2v-1a2 2 0 0 1 2 -2h.5 M16 17a5.698 5.698 0 0 0 4.467 -7.932l-.467 -1.068 M10 10v.01 M19 8a1 1 0 1 0 2 0a1 1 0 1 0 -2 0"
    case .bellSchoolOff:
      "M3 3l18 18 M7.323 4.63a6 6 0 0 1 8.047 8.047 M14.243 14.243a6 6 0 0 1 -8.486 -8.486 M16 17v1a2 2 0 0 1 -2 2h-8a2 2 0 0 1 -2 -2v-1a2 2 0 0 1 2 -2h.5 M16 17a5.698 5.698 0 0 0 0.827 -0.173 M18.627 15.939a5.698 5.698 0 0 0 1.84 -6.871l-.467 -1.068 M19 8a1 1 0 1 0 2 0a1 1 0 1 0 -2 0"
    case .bookmark:
      "M18 7v14l-6 -4l-6 4v-14a4 4 0 0 1 4 -4h4a4 4 0 0 1 4 4"
    case .calendarMonth:
      "M4 7a2 2 0 0 1 2 -2h12a2 2 0 0 1 2 2v12a2 2 0 0 1 -2 2h-12a2 2 0 0 1 -2 -2v-12 M16 3v4 M8 3v4 M4 11h16 M8 14v4 M12 14v4 M16 14v4"
    case .camera:
      "M5 7h1a2 2 0 0 0 2 -2a1 1 0 0 1 1 -1h6a1 1 0 0 1 1 1a2 2 0 0 0 2 2h1a2 2 0 0 1 2 2v9a2 2 0 0 1 -2 2h-14a2 2 0 0 1 -2 -2v-9a2 2 0 0 1 2 -2 M9 13a3 3 0 1 0 6 0a3 3 0 0 0 -6 0"
    case .cameraRotate:
      "M5 7h1a2 2 0 0 0 2 -2a1 1 0 0 1 1 -1h6a1 1 0 0 1 1 1a2 2 0 0 0 2 2h1a2 2 0 0 1 2 2v9a2 2 0 0 1 -2 2h-14a2 2 0 0 1 -2 -2v-9a2 2 0 0 1 2 -2 M11.245 15.904a3 3 0 0 0 3.755 -2.904m-2.25 -2.905a3 3 0 0 0 -3.75 2.905 M14 13h2v2 M10 13h-2v-2"
    case .check:
      "M5 12l5 5l10 -10"
    case .chevronDown:
      "M6 9l6 6l6 -6"
    case .chevronLeft:
      "M15 6l-6 6l6 6"
    case .chevronRight:
      "M9 6l6 6l-6 6"
    case .chevronUp:
      "M6 15l6 -6l6 6"
    case .circleMinus:
      "M3 12a9 9 0 1 0 18 0a9 9 0 1 0 -18 0 M9 12l6 0"
    case .clock:
      "M3 12a9 9 0 1 0 18 0a9 9 0 0 0 -18 0 M12 7v5l3 3"
    case .copy:
      "M7 9.667a2.667 2.667 0 0 1 2.667 -2.667h8.666a2.667 2.667 0 0 1 2.667 2.667v8.666a2.667 2.667 0 0 1 -2.667 2.667h-8.666a2.667 2.667 0 0 1 -2.667 -2.667l0 -8.666 M4.012 16.737a2.005 2.005 0 0 1 -1.012 -1.737v-10c0 -1.1 .9 -2 2 -2h10c.75 0 1.158 .385 1.5 1"
    case .database:
      "M4 6a8 3 0 1 0 16 0a8 3 0 1 0 -16 0 M4 6v6a8 3 0 0 0 16 0v-6 M4 12v6a8 3 0 0 0 16 0v-6"
    case .deviceLaptop:
      "M3 19l18 0 M5 7a1 1 0 0 1 1 -1h12a1 1 0 0 1 1 1v8a1 1 0 0 1 -1 1h-12a1 1 0 0 1 -1 -1z"
    case .deviceFloppy:
      "M6 4h10l4 4v10a2 2 0 0 1 -2 2h-12a2 2 0 0 1 -2 -2v-12a2 2 0 0 1 2 -2 M10 14a2 2 0 1 0 4 0a2 2 0 1 0 -4 0 M14 4l0 4l-6 0l0 -4"
    case .dotsVertical:
      "M11 12a1 1 0 1 0 2 0a1 1 0 1 0 -2 0 M11 19a1 1 0 1 0 2 0a1 1 0 1 0 -2 0 M11 5a1 1 0 1 0 2 0a1 1 0 1 0 -2 0"
    case .download:
      "M4 17v2a2 2 0 0 0 2 2h12a2 2 0 0 0 2 -2v-2 M7 11l5 5l5 -5 M12 4l0 12"
    case .exclamationMark:
      "M12 19h.01 M12 15v-10"
    case .externalLink:
      "M12 6h-6a2 2 0 0 0 -2 2v10a2 2 0 0 0 2 2h10a2 2 0 0 0 2 -2v-6 M11 13l9 -9 M15 4h5v5"
    case .eye:
      "M10 12a2 2 0 1 0 4 0a2 2 0 0 0 -4 0 M21 12c-2.4 4 -5.4 6 -9 6c-3.6 0 -6.6 -2 -9 -6c2.4 -4 5.4 -6 9 -6c3.6 0 6.6 2 9 6"
    case .eyeOff:
      "M10.585 10.587a2 2 0 0 0 2.829 2.828 M16.681 16.673a8.717 8.717 0 0 1 -4.681 1.327c-3.6 0 -6.6 -2 -9 -6c1.272 -2.12 2.712 -3.678 4.32 -4.674m2.86 -1.146a9.055 9.055 0 0 1 1.82 -.18c3.6 0 6.6 2 9 6c-.666 1.11 -1.379 2.067 -2.138 2.87 M3 3l18 18"
    case .faceId:
      "M4 8v-2a2 2 0 0 1 2 -2h2 M4 16v2a2 2 0 0 0 2 2h2 M16 4h2a2 2 0 0 1 2 2v2 M16 20h2a2 2 0 0 0 2 -2v-2 M9 10l.01 0 M15 10l.01 0 M9.5 15a3.5 3.5 0 0 0 5 0"
    case .fileDescription:
      "M14 3v4a1 1 0 0 0 1 1h4 M17 21h-10a2 2 0 0 1 -2 -2v-14a2 2 0 0 1 2 -2h7l5 5v11a2 2 0 0 1 -2 2 M9 17h6 M9 13h6"
    case .fingerprint:
      "M18.9 7a8 8 0 0 1 1.1 5v1a6 6 0 0 0 .8 3 M8 11a4 4 0 0 1 8 0v1a10 10 0 0 0 2 6 M12 11v2a14 14 0 0 0 2.5 8 M8 15a18 18 0 0 0 1.8 6 M4.9 19a22 22 0 0 1 -.9 -7v-1a8 8 0 0 1 12 -6.95"
    case .headphones:
      "M4 15a2 2 0 0 1 2 -2h1a2 2 0 0 1 2 2v3a2 2 0 0 1 -2 2h-1a2 2 0 0 1 -2 -2z M15 15a2 2 0 0 1 2 -2h1a2 2 0 0 1 2 2v3a2 2 0 0 1 -2 2h-1a2 2 0 0 1 -2 -2z M4 15v-3a8 8 0 0 1 16 0v3"
    case .infoCircle:
      "M3 12a9 9 0 1 0 18 0a9 9 0 0 0 -18 0 M12 9h.01 M11 12h1v4h1"
    case .link:
      "M9 15l6 -6 M11 6l.463 -.536a5 5 0 0 1 7.071 7.072l-.534 .464 M13 18l-.397 .534a5.068 5.068 0 0 1 -7.127 0a4.972 4.972 0 0 1 0 -7.071l.524 -.463"
    case .lock:
      "M5 13a2 2 0 0 1 2 -2h10a2 2 0 0 1 2 2v6a2 2 0 0 1 -2 2h-10a2 2 0 0 1 -2 -2v-6 M11 16a1 1 0 1 0 2 0a1 1 0 0 0 -2 0 M8 11v-4a4 4 0 1 1 8 0v4"
    case .lockOpen:
      "M5 13a2 2 0 0 1 2 -2h10a2 2 0 0 1 2 2v6a2 2 0 0 1 -2 2h-10a2 2 0 0 1 -2 -2v-6 M11 16a1 1 0 1 0 2 0a1 1 0 0 0 -2 0 M8 11v-5a4 4 0 0 1 8 0"
    case .logout:
      "M14 8v-2a2 2 0 0 0 -2 -2h-7a2 2 0 0 0 -2 2v12a2 2 0 0 0 2 2h7a2 2 0 0 0 2 -2v-2 M9 12h12l-3 -3 M18 15l3 -3"
    case .mask:
      "M3 8a2 2 0 0 1 2 -2h14a2 2 0 0 1 2 2v2c0 3.5 -2.5 6 -5.5 6c-1.5 0 -2.2 -.8 -3.5 -.8s-2 .8 -3.5 .8c-3 0 -5.5 -2.5 -5.5 -6v-2 M6.5 10.5h3 M14.5 10.5h3"
    case .messageCircle:
      "M3 20l1.3 -3.9c-2.324 -3.437 -1.426 -7.872 2.1 -10.374c3.526 -2.501 8.59 -2.296 11.845 .48c3.255 2.777 3.695 7.266 1.029 10.501c-2.666 3.235 -7.615 4.215 -11.574 2.293l-4.7 1"
    case .messageCircleCheck:
      "M11.042 19.933a9.798 9.798 0 0 1 -3.342 -.933l-4.7 1l1.3 -3.9c-2.324 -3.437 -1.426 -7.872 2.1 -10.374c3.526 -2.501 8.59 -2.296 11.845 .48c2.127 1.814 3.052 4.36 2.694 6.808 M15 19l2 2l4 -4"
    case .messageCirclePlus:
      "M12.007 19.98a9.869 9.869 0 0 1 -4.307 -.98l-4.7 1l1.3 -3.9c-2.324 -3.437 -1.426 -7.872 2.1 -10.374c3.526 -2.501 8.59 -2.296 11.845 .48c1.992 1.7 2.93 4.04 2.747 6.34 M16 19h6 M19 16v6"
    case .messageCircleUnread:
      "M20.752 10.063C21.370 12.295 20.900 14.734 19.274 16.707C16.608 19.942 11.659 20.922 7.700 19.000L3 20L4.3 16.1C1.976 12.663 2.874 8.228 6.400 5.726C8.635 4.141 11.488 3.643 14.107 4.197"
    case .messagesOff:
      "M3 3l18 18 M11 11a1 1 0 0 1 -1 -1m0 -3.968v-2.032a1 1 0 0 1 1 -1h9a1 1 0 0 1 1 1v10l-3 -3h-3 M14 15v2a1 1 0 0 1 -1 1h-7l-3 3v-10a1 1 0 0 1 1 -1h2"
    case .microphone:
      "M9 5a3 3 0 0 1 3 -3a3 3 0 0 1 3 3v5a3 3 0 0 1 -3 3a3 3 0 0 1 -3 -3l0 -5 M5 10a7 7 0 0 0 14 0 M8 21l8 0 M12 17l0 4"
    case .movie:
      "M4 6a2 2 0 0 1 2 -2h12a2 2 0 0 1 2 2v12a2 2 0 0 1 -2 2h-12a2 2 0 0 1 -2 -2l0 -12 M8 4l0 16 M16 4l0 16 M4 8l4 0 M4 16l4 0 M4 12l16 0 M16 8l4 0 M16 16l4 0"
    case .paperclip:
      "M15 7l-6.5 6.5a1.5 1.5 0 0 0 3 3l6.5 -6.5a3 3 0 0 0 -6 -6l-6.5 6.5a4.5 4.5 0 0 0 9 9l6.5 -6.5"
    case .pencil:
      "M4 20h4l10.5 -10.5a2.828 2.828 0 1 0 -4 -4l-10.5 10.5v4 M13.5 6.5l4 4"
    case .maskFilled:
      "M13.192 9h6.616a2 2 0 0 1 1.992 2.183l-.567 6.182a4 4 0 0 1 -3.983 3.635h-1.5a4 4 0 0 1 -3.983 -3.635l-.567 -6.182a2 2 0 0 1 1.992 -2.183z M14.1 13a.9 .9 0 1 0 1.8 0a.9 .9 0 1 0 -1.8 0 M17.1 13a.9 .9 0 1 0 1.8 0a.9 .9 0 1 0 -1.8 0 M15 16.3v.7c1 .667 2 .667 3 0v-.7c-1 .667 -2 .667 -3 0z M8.632 15.982a4.037 4.037 0 0 1 -.382 .018h-1.5a4 4 0 0 1 -3.983 -3.635l-.567 -6.182a2 2 0 0 1 1.992 -2.183h6.616a2 2 0 0 1 2 2V12H11.7V15.982z M5.1 8a.9 .9 0 1 0 1.8 0a.9 .9 0 1 0 -1.8 0 M8.1 8a.9 .9 0 1 0 1.8 0a.9 .9 0 1 0 -1.8 0 M6 12.7c.764 -.51 1.528 -.63 2.291 -.36v-.7c-.763 -.27 -1.527 -.15 -2.291 .36z"
    case .crop:
      "M8 5v10a1 1 0 0 0 1 1h10 M5 8h10a1 1 0 0 1 1 1v10"
    case .brush:
      "M3 21v-4a4 4 0 1 1 4 4h-4 M21 3a16 16 0 0 0 -12.8 10.2 M21 3a16 16 0 0 1 -10.2 12.8 M10.6 9a9 9 0 0 1 4.4 4.4"
    case .droplet:
      "M7.502 19.423c2.602 2.105 6.395 2.105 8.996 0c2.602 -2.105 3.262 -5.708 1.566 -8.546l-4.89 -7.26c-.42 -.625 -1.287 -.803 -1.936 -.397a1.376 1.376 0 0 0 -.41 .397l-4.893 7.26c-1.695 2.838 -1.035 6.441 1.567 8.546z"
    case .rotateClockwise:
      "M9 4.55a8 8 0 0 1 6 14.9m0 -4.45v5h5 M5.63 7.16l0 .01 M4.06 11l0 .01 M4.63 15.1l0 .01 M7.16 18.37l0 .01 M11.55 20l0 .01"
    case .phone:
      "M5 4h4l2 5l-2.5 1.5a11 11 0 0 0 5 5l1.5 -2.5l5 2v4a2 2 0 0 1 -2 2a16 16 0 0 1 -15 -15a2 2 0 0 1 2 -2"
    case .phoneIncoming:
      "M5 4h4l2 5l-2.5 1.5a11 11 0 0 0 5 5l1.5 -2.5l5 2v4a2 2 0 0 1 -2 2a16 16 0 0 1 -15 -15a2 2 0 0 1 2 -2 M15 9l5 -5 M15 5v4h4"
    case .phoneOutgoing:
      "M5 4h4l2 5l-2.5 1.5a11 11 0 0 0 5 5l1.5 -2.5l5 2v4a2 2 0 0 1 -2 2a16 16 0 0 1 -15 -15a2 2 0 0 1 2 -2 M15 9l5 -5 M16 4l4 0l0 4"
    case .phoneX:
      "M5 4h4l2 5l-2.5 1.5a11 11 0 0 0 5 5l1.5 -2.5l5 2v4a2 2 0 0 1 -2 2a16 16 0 0 1 -15 -15a2 2 0 0 1 2 -2 M15 3l6 6 M21 3l-6 6"
    case .phoneOff:
      "M3 21l18 -18 M5.831 14.161a15.946 15.946 0 0 1 -2.831 -8.161a2 2 0 0 1 2 -2h4l2 5l-2.5 1.5c.108 .22 .223 .435 .345 .645m1.751 2.277c.843 .84 1.822 1.544 2.904 2.078l1.5 -2.5l5 2v4a2 2 0 0 1 -2 2a15.963 15.963 0 0 1 -10.344 -4.657"
    case .photo:
      "M15 8h.01 M3 6a3 3 0 0 1 3 -3h12a3 3 0 0 1 3 3v12a3 3 0 0 1 -3 3h-12a3 3 0 0 1 -3 -3v-12 M3 16l5 -5c.928 -.893 2.072 -.893 3 0l5 5 M14 14l1 -1c.928 -.893 2.072 -.893 3 0l3 3"
    case .photoOff:
      "M15 8h.01 M7 3h11a3 3 0 0 1 3 3v11m-.856 3.099a2.991 2.991 0 0 1 -2.144 .901h-12a3 3 0 0 1 -3 -3v-12c0 -.845 .349 -1.608 .91 -2.153 M3 16l5 -5c.928 -.893 2.072 -.893 3 0l5 5 M16.33 12.338c.574 -.054 1.155 .166 1.67 .662l3 3 M3 3l18 18"
    case .pin:
      "M15 4.5l-4 4l-4 1.5l-1.5 1.5l7 7l1.5 -1.5l1.5 -4l4 -4 M9 15l-4.5 4.5 M14.5 4l5.5 5.5"
    case .pinnedOff:
      "M9 4v1 M9 9v1l-2 4v2h9 M16 12l-1 -2v-6 M12 16v5 M8 4h8 M3 3l18 18"
    case .plus:
      "M12 5l0 14 M5 12l14 0"
    case .refresh:
      "M20 11a8.1 8.1 0 0 0 -15.5 -2m-.5 -4v4h4 M4 13a8.1 8.1 0 0 0 15.5 2m.5 4v-4h-4"
    case .rosetteDiscountCheck:
      "M5 7.2a2.2 2.2 0 0 1 2.2 -2.2h1a2.2 2.2 0 0 0 1.55 -.64l.7 -.7a2.2 2.2 0 0 1 3.12 0l.7 .7c.412 .41 .97 .64 1.55 .64h1a2.2 2.2 0 0 1 2.2 2.2v1c0 .58 .23 1.138 .64 1.55l.7 .7a2.2 2.2 0 0 1 0 3.12l-.7 .7a2.2 2.2 0 0 0 -.64 1.55v1a2.2 2.2 0 0 1 -2.2 2.2h-1a2.2 2.2 0 0 0 -1.55 .64l-.7 .7a2.2 2.2 0 0 1 -3.12 0l-.7 -.7a2.2 2.2 0 0 0 -1.55 -.64h-1a2.2 2.2 0 0 1 -2.2 -2.2v-1a2.2 2.2 0 0 0 -.64 -1.55l-.7 -.7a2.2 2.2 0 0 1 0 -3.12l.7 -.7a2.2 2.2 0 0 0 .64 -1.55v-1 M9 12l2 2l4 -4"
    case .search:
      "M3 10a7 7 0 1 0 14 0a7 7 0 1 0 -14 0 M21 21l-6 -6"
    case .send:
      "M10 14l11 -11 M21 3l-6.5 18a.55 .55 0 0 1 -1 0l-3.5 -7l-7 -3.5a.55 .55 0 0 1 0 -1l18 -6.5"
    case .settings:
      "M10.325 4.317c.426 -1.756 2.924 -1.756 3.35 0a1.724 1.724 0 0 0 2.573 1.066c1.543 -.94 3.31 .826 2.37 2.37a1.724 1.724 0 0 0 1.065 2.572c1.756 .426 1.756 2.924 0 3.35a1.724 1.724 0 0 0 -1.066 2.573c.94 1.543 -.826 3.31 -2.37 2.37a1.724 1.724 0 0 0 -2.572 1.065c-.426 1.756 -2.924 1.756 -3.35 0a1.724 1.724 0 0 0 -2.573 -1.066c-1.543 .94 -3.31 -.826 -2.37 -2.37a1.724 1.724 0 0 0 -1.065 -2.572c-1.756 -.426 -1.756 -2.924 0 -3.35a1.724 1.724 0 0 0 1.066 -2.573c-.94 -1.543 .826 -3.31 2.37 -2.37c1 .608 2.296 .07 2.572 -1.065 M9 12a3 3 0 1 0 6 0a3 3 0 0 0 -6 0"
    case .share:
      "M3 12a3 3 0 1 0 6 0a3 3 0 1 0 -6 0 M15 6a3 3 0 1 0 6 0a3 3 0 1 0 -6 0 M15 18a3 3 0 1 0 6 0a3 3 0 1 0 -6 0 M8.7 10.7l6.6 -3.4 M8.7 13.3l6.6 3.4"
    case .sun:
      "M8 12a4 4 0 1 0 8 0a4 4 0 1 0 -8 0 M3 12h1m8 -9v1m8 8h1m-9 8v1m-6.4 -15.4l.7 .7m12.1 -.7l-.7 .7m0 11.4l.7 .7m-12.1 -.7l-.7 .7"
    case .trash:
      "M4 7l16 0 M10 11l0 6 M14 11l0 6 M5 7l1 12a2 2 0 0 0 2 2h8a2 2 0 0 0 2 -2l1 -12 M9 7v-3a1 1 0 0 1 1 -1h4a1 1 0 0 1 1 1v3"
    case .user:
      "M8 7a4 4 0 1 0 8 0a4 4 0 0 0 -8 0 M6 21v-2a4 4 0 0 1 4 -4h4a4 4 0 0 1 4 4v2"
    case .userCheck:
      "M8 7a4 4 0 1 0 8 0a4 4 0 0 0 -8 0 M6 21v-2a4 4 0 0 1 4 -4h4 M15 19l2 2l4 -4"
    case .userMinus:
      "M8 7a4 4 0 1 0 8 0a4 4 0 0 0 -8 0 M6 21v-2a4 4 0 0 1 4 -4h4c.348 0 .686 .045 1.009 .128 M16 19h6"
    case .userPlus:
      "M8 7a4 4 0 1 0 8 0a4 4 0 0 0 -8 0 M16 19h6 M19 16v6 M6 21v-2a4 4 0 0 1 4 -4h4"
    case .users:
      "M5 7a4 4 0 1 0 8 0a4 4 0 1 0 -8 0 M3 21v-2a4 4 0 0 1 4 -4h4a4 4 0 0 1 4 4v2 M16 3.13a4 4 0 0 1 0 7.75 M21 21v-2a4 4 0 0 0 -3 -3.85"
    case .video:
      "M15 10l4.553 -2.276a1 1 0 0 1 1.447 .894v6.764a1 1 0 0 1 -1.447 .894l-4.553 -2.276v-4 M3 8a2 2 0 0 1 2 -2h8a2 2 0 0 1 2 2v8a2 2 0 0 1 -2 2h-8a2 2 0 0 1 -2 -2l0 -8"
    case .videoOff:
      "M3 3l18 18 M15 11v-1l4.553 -2.276a1 1 0 0 1 1.447 .894v6.764a1 1 0 0 1 -.675 .946 M10 6h3a2 2 0 0 1 2 2v3m0 4v1a2 2 0 0 1 -2 2h-8a2 2 0 0 1 -2 -2v-8a2 2 0 0 1 2 -2"
    case .volume2:
      "M15 8a5 5 0 0 1 0 8 M6 15h-2a1 1 0 0 1 -1 -1v-4a1 1 0 0 1 1 -1h2l3.5 -4.5a.8 .8 0 0 1 1.5 .5v14a.8 .8 0 0 1 -1.5 .5l-3.5 -4.5"
    case .volumeOff:
      "M15 8a5 5 0 0 1 1.912 4.934m-1.377 2.602a5 5 0 0 1 -.535 .464 M17.7 5a9 9 0 0 1 2.362 11.086m-1.676 2.299a9 9 0 0 1 -.686 .615 M9.069 5.054l.431 -.554a.8 .8 0 0 1 1.5 .5v2m0 4v8a.8 .8 0 0 1 -1.5 .5l-3.5 -4.5h-2a1 1 0 0 1 -1 -1v-4a1 1 0 0 1 1 -1h2l1.294 -1.664 M3 3l18 18"
    case .x:
      "M18 6l-12 12 M6 6l12 12"
    case .bellSchoolFilled:
      "M4 10a6 6 0 1 1 12 0a6 6 0 1 1 -12 0z M13.5 15h.5a2 2 0 0 1 2 2v1a2 2 0 0 1 -2 2h-8a2 2 0 0 1 -2 -2v-1a2 2 0 0 1 2 -2h.5z M9 10a1 1 0 1 0 2 0a1 1 0 1 0 -2 0z M19 8a1 1 0 1 0 2 0a1 1 0 1 0 -2 0z"
    case .circleCheckFilled:
      "M17 3.34a10 10 0 1 1 -14.995 8.984l-.005 -.324l.005 -.324a10 10 0 0 1 14.995 -8.336zm-1.293 5.953a1 1 0 0 0 -1.32 -.083l-.094 .083l-3.293 3.292l-1.293 -1.292l-.094 -.083a1 1 0 0 0 -1.403 1.403l.083 .094l2 2l.094 .083a1 1 0 0 0 1.226 0l.094 -.083l4 -4l.083 -.094a1 1 0 0 0 -.083 -1.32z"
    case .messageCircleFilled:
      "M5.821 4.91c3.899 -2.765 9.468 -2.539 13.073 .535c3.667 3.129 4.168 8.238 1.152 11.898c-2.841 3.447 -7.965 4.583 -12.231 2.805l-.233 -.101l-4.374 .931l-.04 .006l-.035 .007h-.018l-.022 .005h-.038l-.033 .004l-.021 -.001l-.023 .001l-.033 -.003h-.035l-.022 -.004l-.022 -.002l-.035 -.007l-.034 -.005l-.016 -.004l-.024 -.005l-.049 -.016l-.024 -.005l-.011 -.005l-.022 -.007l-.045 -.02l-.03 -.012l-.011 -.006l-.014 -.006l-.031 -.018l-.045 -.024l-.016 -.011l-.037 -.026l-.04 -.027l-.002 -.004l-.013 -.009l-.043 -.04l-.025 -.02l-.006 -.007l-.056 -.062l-.013 -.014l-.011 -.014l-.039 -.056l-.014 -.019l-.005 -.01l-.042 -.073l-.007 -.012l-.004 -.008l-.007 -.012l-.014 -.038l-.02 -.042l-.004 -.016l-.004 -.01l-.017 -.061l-.007 -.018l-.002 -.015l-.005 -.019l-.005 -.033l-.008 -.042l-.002 -.031l-.003 -.01v-.016l-.004 -.054l.001 -.036l.001 -.023l.002 -.053l.004 -.025v-.019l.008 -.035l.005 -.034l.005 -.02l.004 -.02l.018 -.06l.003 -.013l1.15 -3.45l-.022 -.037c-2.21 -3.747 -1.209 -8.391 2.413 -11.119z"
    case .phoneFilled:
      "M9 3a1 1 0 0 1 .877 .519l.051 .11l2 5a1 1 0 0 1 -.313 1.16l-.1 .068l-1.674 1.004l.063 .103a10 10 0 0 0 3.132 3.132l.102 .062l1.005 -1.672a1 1 0 0 1 1.113 -.453l.115 .039l5 2a1 1 0 0 1 .622 .807l.007 .121v4c0 1.657 -1.343 3 -3.06 2.998c-8.579 -.521 -15.418 -7.36 -15.94 -15.998a3 3 0 0 1 2.824 -2.995l.176 -.005h4z"
    case .microphoneOffFilled:
      "M9 5a3 3 0 0 1 6 0v5a3 3 0 0 1 -.13 .874m-2 2a3 3 0 0 1 -3.87 -2.872v-1"
    case .playerPauseFilled:
      "M9 4h-2a2 2 0 0 0 -2 2v12a2 2 0 0 0 2 2h2a2 2 0 0 0 2 -2v-12a2 2 0 0 0 -2 -2z M17 4h-2a2 2 0 0 0 -2 2v12a2 2 0 0 0 2 2h2a2 2 0 0 0 2 -2v-12a2 2 0 0 0 -2 -2z"
    case .playerPlayFilled:
      "M6 4v16a1 1 0 0 0 1.524 .852l13 -8a1 1 0 0 0 0 -1.704l-13 -8a1 1 0 0 0 -1.524 .852z"
    case .playerStopFilled:
      "M17 4h-10a3 3 0 0 0 -3 3v10a3 3 0 0 0 3 3h10a3 3 0 0 0 3 -3v-10a3 3 0 0 0 -3 -3z"
    case .videoFilled:
      "M20.117 7.625a1 1 0 0 0 -.564 .1l-4.553 2.275v4l4.553 2.275a1 1 0 0 0 1.447 -.892v-6.766a1 1 0 0 0 -.883 -.992z M5 5c-1.645 0 -3 1.355 -3 3v8c0 1.645 1.355 3 3 3h8c1.645 0 3 -1.355 3 -3v-8c0 -1.645 -1.355 -3 -3 -3z"
    case .volume2Filled:
      "M6 15h-2a1 1 0 0 1 -1 -1v-4a1 1 0 0 1 1 -1h2l3.5 -4.5a.8 .8 0 0 1 1.5 .5v14a.8 .8 0 0 1 -1.5 .5l-3.5 -4.5z"
    case .userFilled:
      "M12 2a5 5 0 1 1 -5 5l.005 -.217a5 5 0 0 1 4.995 -4.783z M14 14a5 5 0 0 1 5 5v1a2 2 0 0 1 -2 2h-10a2 2 0 0 1 -2 -2v-1a5 5 0 0 1 5 -5h4z"
    case .settingsFilled:
      "M14.647 4.081a.724 .724 0 0 0 1.08 .448c2.439 -1.485 5.23 1.305 3.745 3.744a.724 .724 0 0 0 .447 1.08c2.775 .673 2.775 4.62 0 5.294a.724 .724 0 0 0 -.448 1.08c1.485 2.439 -1.305 5.23 -3.744 3.745a.724 .724 0 0 0 -1.08 .447c-.673 2.775 -4.62 2.775 -5.294 0a.724 .724 0 0 0 -1.08 -.448c-2.439 1.485 -5.23 -1.305 -3.745 -3.744a.724 .724 0 0 0 -.447 -1.08c-2.775 -.673 -2.775 -4.62 0 -5.294a.724 .724 0 0 0 .448 -1.08c-1.485 -2.439 1.305 -5.23 3.744 -3.745a.722 .722 0 0 0 1.08 -.447c.673 -2.775 4.62 -2.775 5.294 0zm-2.647 4.919a3 3 0 1 0 0 6a3 3 0 0 0 0 -6"
    }
  }

  /// The strokes drawn over the fill of a `filledWithStroke` icon, at the outline stroke width.
  var strokePathData: String? {
    switch self {
    case .microphoneOffFilled:
      "M3 3l18 18 M5 10a7 7 0 0 0 10.846 5.85m2 -2a6.967 6.967 0 0 0 1.152 -3.85 M8 21l8 0 M12 17l0 4"
    case .volume2Filled:
      "M15 8a5 5 0 0 1 0 8"
    case .bellSchoolFilled:
      "M16 17a5.698 5.698 0 0 0 4.467 -7.932l-.467 -1.068 M19 8a1 1 0 1 0 2 0a1 1 0 1 0 -2 0"
    default:
      nil
    }
  }

  /// The dot of an icon that carries one, filled in the theme accent whatever the tint of the rest.
  var accentPathData: String? {
    switch self {
    case .messageCircleUnread:
      "M15.245 6.206a3 3 0 1 0 6 0a3 3 0 1 0 -6 0z"
    default:
      nil
    }
  }

  /// The icon drawn into whatever frame it is given.
  @ViewBuilder
  var glyph: some View {
    let path = VectorPath(pathData, viewport: Self.viewport)
    switch style {
    case .outline:
      path.stroke(
        style: StrokeStyle(lineWidth: Self.strokeWidth, lineCap: .round, lineJoin: .round))
    case .filled:
      path.fill()
    case .filledWithStroke:
      ZStack {
        path.fill()
        VectorPath(strokePathData ?? "", viewport: Self.viewport)
          .stroke(
            style: StrokeStyle(lineWidth: Self.strokeWidth, lineCap: .round, lineJoin: .round))
      }
    }
  }

  /// The icon as a template image of `size` points, rendered at `scale`, for a `Text` to draw
  /// inline in its foreground style.
  @MainActor
  public func inlineImage(size: CGFloat, scale: CGFloat) -> Image {
    let renderer = ImageRenderer(content: glyph.frame(width: size, height: size))
    renderer.scale = scale
    return Image(uiImage: (renderer.uiImage ?? UIImage()).withRenderingMode(.alwaysTemplate))
  }

  /// The glyph of how a call went; a call nobody picked up reads by who placed it.
  public static func call(outcome: CallOutcome, direction: CallDirection) -> NyxIcon {
    switch outcome {
    case .declined: .phoneOff
    case .missed, .cancelled, .failed, .busy: direction == .incoming ? .phoneX : .phoneOutgoing
    case .answered, .inProgress: direction == .incoming ? .phoneIncoming : .phoneOutgoing
    }
  }
}

/// A `NyxIcon` of `size` points, tinted with the foreground style. It is hidden from VoiceOver
/// unless it has a label.
public struct NyxIconView: View {
  let icon: NyxIcon
  var size: CGFloat = NyxDimensions.iconSizeMedium
  var label: String?

  /// `size` defaults to `iconSizeMedium`, 24 points; `label` is the accessibility label.
  public init(
    icon: NyxIcon, size: CGFloat = NyxDimensions.iconSizeMedium, label: String? = nil
  ) {
    self.icon = icon
    self.size = size
    self.label = label
  }

  @Environment(\.nyxTheme) private var theme
  @Environment(\.isEnabled) private var isEnabled

  public var body: some View {
    ZStack {
      icon.glyph
      if let accent = icon.accentPathData {
        VectorPath(accent, viewport: NyxIcon.viewport)
          .fill(theme.colors.accent.color)
          .opacity(isEnabled ? 1 : 0.4)
      }
    }
    .frame(width: size, height: size)
    .flipsForRightToLeftLayoutDirection(icon.isAutoMirrored)
    .accessibilityLabelOrHidden(label)
  }
}

extension View {
  /// Labels this view for VoiceOver with `label`, or hides it when `label` is nil.
  @ViewBuilder
  func accessibilityLabelOrHidden(_ label: String?) -> some View {
    if let label {
      accessibilityLabel(label)
    } else {
      accessibilityHidden(true)
    }
  }
}
