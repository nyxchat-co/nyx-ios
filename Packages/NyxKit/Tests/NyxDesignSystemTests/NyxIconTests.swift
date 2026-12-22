import Foundation
import SwiftUI
import Testing

@testable import NyxDesignSystem

/// `NyxIcon`: every icon carries path data that reads and draws inside its 24 box.
struct NyxIconTests {
  @Test(
    "every icon's path parses to a non-empty path inside the 24 box", arguments: NyxIcon.allCases)
  func pathFitsTheBox(icon: NyxIcon) throws {
    let commands = try #require(VectorPath.parse(icon.pathData))
    #expect(!commands.isEmpty)

    let bounds = VectorPath(icon.pathData, viewport: NyxIcon.viewport)
      .path(in: CGRect(origin: .zero, size: NyxIcon.viewport)).boundingRect
    #expect(!bounds.isEmpty)
    #expect(CGRect(origin: .zero, size: NyxIcon.viewport).contains(bounds))
  }

  @Test("an outline icon is stroked and a filled one is filled")
  func styles() {
    #expect(NyxIcon.messageCircle.style == .outline)
    #expect(NyxIcon.messageCircleFilled.style == .filled)
    #expect(
      NyxIcon.allCases.filter { $0.style == .filled }.allSatisfy { $0.rawValue.hasSuffix("Filled") }
    )
    #expect(NyxIcon.strokeWidth == 1.25)
  }

  @Test("the icons that point in a reading direction mirror in right-to-left layouts")
  func autoMirrored() {
    #expect(NyxIcon.chevronLeft.isAutoMirrored)
    #expect(NyxIcon.send.isAutoMirrored)
    #expect(NyxIcon.arrowBackUp.isAutoMirrored)
    #expect(!NyxIcon.arrowNarrowDown.isAutoMirrored)
    #expect(!NyxIcon.chevronDown.isAutoMirrored)
  }

  @Test("the tab icons are filled while selected and outlined otherwise")
  func filledAndOutline() {
    for icon: NyxIcon in [.messageCircleFilled, .phoneFilled, .settingsFilled, .userFilled] {
      #expect(icon.style == .filled)
    }
    #expect(NyxIcon.bellSchoolFilled.style == .filledWithStroke)
  }

  @Test("the filled Whistles bell parses, fits the box, and carries its handle and ring strokes")
  func bellSchoolFilledParses() throws {
    let icon = NyxIcon.bellSchoolFilled
    for data in [icon.pathData, try #require(icon.strokePathData)] {
      let commands = try #require(VectorPath.parse(data))
      #expect(!commands.isEmpty)
      let bounds = VectorPath(data, viewport: NyxIcon.viewport)
        .path(in: CGRect(origin: .zero, size: NyxIcon.viewport)).boundingRect
      #expect(CGRect(origin: .zero, size: NyxIcon.viewport).contains(bounds))
    }
  }

  @Test("a path of several shapes keeps each of its moves")
  func severalShapes() throws {
    let commands = try #require(VectorPath.parse(NyxIcon.playerPauseFilled.pathData))
    let moves = commands.filter { if case .move = $0 { true } else { false } }
    #expect(moves.count == 2)
  }
}

/// The look is one icon type: the Material and Phosphor icon sets are gone from the sources.
struct IconRatchetTests {
  @Test("should draw no MaterialIcon, PhosphorIcon or StrokedDrawable anywhere in the sources")
  func oldIconSetsAreGone() throws {
    let sources = URL(filePath: #filePath)
      .deletingLastPathComponent()  // NyxDesignSystemTests
      .deletingLastPathComponent()  // Tests
      .deletingLastPathComponent()  // NyxKit
      .appending(path: "Sources", directoryHint: .isDirectory)
    let files = try #require(
      FileManager.default.enumerator(at: sources, includingPropertiesForKeys: nil))
    let old = try Regex(#"MaterialIcon|PhosphorIcon|StrokedDrawable"#)
    var offenders: [String] = []
    for case let url as URL in files where url.pathExtension == "swift" {
      if try String(contentsOf: url, encoding: .utf8).contains(old) {
        offenders.append(url.lastPathComponent)
      }
    }
    #expect(offenders.isEmpty, "old icon sets in \(offenders)")
  }
}
