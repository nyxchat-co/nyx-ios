import Testing

@testable import NyxDomain

/// `User`, `PinAttemptInfo` and `DeviceIntegrity`: the rules they compute from their fields.
struct UserModelTests {
  private func user(_ displayName: String) -> User {
    User(displayName: displayName, avatar: nil, biometricsEnabled: false)
  }

  @Test("should take the initials of the first two words, uppercased")
  func initials() {
    #expect(user("John Doe").initials == "JD")
    #expect(user("Alice").initials == "A")
    #expect(user("john doe smith").initials == "JD")
    #expect(user("  john   doe ").initials == "JD")
    #expect(user("").initials == "")
    #expect(user("émile zola").initials == "ÉZ")
  }

  @Test("should split words at spaces only, as Kotlin's split(\" \") does")
  func spacesOnly() {
    #expect(user("John\tDoe").initials == "J")
    #expect(user("John\u{A0}Doe").initials == "J")
  }

  @Test(
    "should uppercase a letter only where its uppercase is one character, as uppercaseChar does")
  func singleScalarUppercase() {
    #expect(user("ßeta").initials == "ß")
    #expect(user("\u{1C6}emal").initials == "\u{1C4}")
    #expect(user("e\u{301}mile").initials == "E\u{301}")
  }

  @Test("should take the single-character uppercase Java gives where the full one is longer")
  func javaSimpleUppercase() {
    // Java: toUpperCase('ᾳ') is 'ᾼ' and toUpperCase('ᾀ') is 'ᾈ'; their full uppercase is two
    #expect(user("\u{1FB3}x").initials == "\u{1FBC}")
    #expect(user("\u{1F80}x").initials == "\u{1F88}")
    #expect(User.simpleUppercase("\u{DF}") == "\u{DF}")
    #expect(User.simpleUppercase("\u{149}") == "\u{149}")
    #expect(User.simpleUppercase("\u{FB00}") == "\u{FB00}")
    #expect(User.simpleUppercase("a") == "A")
    #expect(User.simpleUppercase("1") == "1")
  }

  @Test("should keep an emoji whole")
  func emoji() {
    #expect(user("🙂 smile").initials == "🙂S")
  }

  @Test("should start PIN attempts at six left and no lockout")
  func pinAttemptDefaults() {
    #expect(
      PinAttemptInfo()
        == PinAttemptInfo(
          failedAttempts: 0, remainingAttempts: 6, isLockedOut: false, remainingLockoutSeconds: 0))
  }

  @Test("should report a clean device before the first check, and order threat levels")
  func deviceIntegrity() {
    let clean = DeviceIntegrity()

    #expect(clean.isSecure && !clean.isRooted && !clean.isCompromised)
    #expect(clean.threatLevel == .none)
    #expect(clean.rootDetails.isEmpty && clean.integrityDetails.isEmpty)
    #expect(
      DeviceIntegrity.ThreatLevel.allCases.sorted() == [.none, .low, .medium, .high, .critical])
    #expect(DeviceIntegrity.ThreatLevel.medium > .low)
    #expect(DeviceIntegrity.ThreatLevel.high < .critical)
  }
}
