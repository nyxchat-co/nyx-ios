import Foundation
import Testing

@testable import NyxDesignSystem

struct ChatWallpaperTests {
  @Test("the wallpaper alpha is 0.07 in the dark palette and 0.08 in the light one")
  func alphas() {
    #expect(ChatWallpaper.alphaDark == 0.07)
    #expect(ChatWallpaper.alphaLight == 0.08)
  }

  @Test("the chat screen draws the wallpaper")
  func chatScreenUsesIt() throws {
    let source = URL(fileURLWithPath: #filePath)
      .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
      .appendingPathComponent("Sources/FeatureChat/ChatScreen.swift")
    #expect(try String(contentsOf: source, encoding: .utf8).contains("ChatWallpaper()"))
  }
}
