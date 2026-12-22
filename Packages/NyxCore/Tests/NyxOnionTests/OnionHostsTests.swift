import Foundation
import NyxFixtures
import Testing

@testable import NyxOnion

/// `OnionHosts`: the format of the onion addresses a build bakes in, the
/// rule `scripts/tor/onion_hosts.py` applies in the build, and the onion names. The port of
/// nyx-android's `OnionHostsTest` and `TorModuleTest`. Addresses are real version 3 addresses of
/// fixed keys (`OnionFixtures`); the bad ones differ from them in one place.
@Suite
struct OnionHostsTests {
  private func reason(_ raw: String) throws -> InvalidOnionHostsError.Reason {
    do {
      _ = try OnionHosts.parse(raw)
    } catch let error as InvalidOnionHostsError {
      return error.reason
    }
    Issue.record("\(raw.prefix(8)) parsed")
    throw CancellationError()
  }

  // MARK: What passes

  @Test("an empty or blank value is no host, and is not an error")
  func blankIsNoHost() throws {
    for raw in ["", "   ", "\n", "\u{A0}"] {
      #expect(try OnionHosts.parse(raw).isEmpty)
    }
  }

  @Test("one address, and a live address with its spare, in order")
  func liveAndSpare() throws {
    #expect(try OnionHosts.parse(OnionFixtures.live).hosts == [OnionFixtures.live])
    #expect(
      try OnionHosts.parse("\(OnionFixtures.live),\(OnionFixtures.spare)").hosts
        == [OnionFixtures.live, OnionFixtures.spare])
  }

  @Test("blanks around an entry are ignored")
  func blanksIgnored() throws {
    let hosts = try OnionHosts.parse("  \(OnionFixtures.live) ,\t\(OnionFixtures.spare)  ")

    #expect(hosts.hosts == [OnionFixtures.live, OnionFixtures.spare])
  }

  @Test("membership is exact")
  func membershipIsExact() throws {
    let hosts = try OnionHosts.parse(OnionFixtures.live)

    #expect(hosts.contains(OnionFixtures.live))
    #expect(!hosts.contains(OnionFixtures.spare))
    #expect(!hosts.contains("www.\(OnionFixtures.live)"))
    #expect(!hosts.contains(OnionFixtures.live.uppercased()))
    #expect(!hosts.contains(OnionFixtures.live + "\u{301}"))
  }

  @Test("eight addresses pass and the ninth does not")
  func eightPassNinthDoesNot() throws {
    let eight = (0..<8).map { OnionFixtures.address(of: [UInt8](repeating: UInt8($0), count: 32)) }
    #expect(try OnionHosts.parse(eight.joined(separator: ",")).hosts.count == 8)

    let nine = eight + [OnionFixtures.address(of: [UInt8](repeating: 99, count: 32))]
    #expect(try reason(nine.joined(separator: ",")) == .tooMany)
  }

  @Test("addresses of services that run today, which no code of ours made, pass")
  func publishedAddressesPass() throws {
    let published = [
      "duckduckgogg42xjoc72x3sjasowoarfbgcmvfimaftt6twagswzczad.onion",
      "facebookwkhpilnemxj7asaniu7vnjjbiltxjqhye3mhbshg7kx5tfyd.onion",
    ]

    #expect(try OnionHosts.parse(published.joined(separator: ",")).hosts == published)
  }

  // MARK: What the build refuses

  @Test("an entry that is not a version 3 address is refused")
  func notAV3Address() throws {
    let live = OnionFixtures.live
    let bad = [
      "example.com", "mediator.nyxchat.co", "onion", ".onion",
      String(live.dropLast(6)),
      "http://\(live)", "ws://\(live)/ws", "\(live):80", "\(live)/", "\(live).",
      "www.\(live)", "x.\(live)", live.uppercased(),
      live.prefix(1).uppercased() + live.dropFirst(),
      String(live.dropFirst()), "a\(live)",
      live.replacingOccurrences(of: String(live.first!), with: "1"),
      live.replacingOccurrences(of: String(live.first!), with: "8"),
      live.replacingOccurrences(of: ".onion", with: ".OnIoN"),
      "\(live.prefix(20)) \(live.dropFirst(21))",
      // Fifty-six characters that are not ASCII, then ".onion": the right length in UTF-16 units.
      String(repeating: "é", count: 56) + ".onion",
    ]
    for entry in bad {
      #expect(
        try reason("\(entry),\(OnionFixtures.spare)") == .notAV3Address, "\(entry.prefix(12))")
    }
  }

  @Test("a version 2 length name and a wrong version byte are refused")
  func wrongVersion() throws {
    #expect(try reason("expyuzz4wqqyqhjn.onion") == .notAV3Address)
    #expect(
      try reason(OnionFixtures.address(of: [UInt8](repeating: 7, count: 32), version: 2))
        == .notAV3Address)
  }

  @Test("one wrong character anywhere in the label breaks the checksum or the alphabet")
  func oneWrongCharacter() {
    let live = Array(OnionFixtures.live)
    for index in 0..<56 {
      var changed = live
      changed[index] = live[index] == "a" ? "b" : "a"
      #expect((try? OnionHosts.parse(String(changed))) == nil, "a change at \(index) passed")
    }
  }

  @Test("a checksum computed for another key is refused")
  func checksumOfAnotherKey() throws {
    let other = OnionFixtures.address(of: [UInt8](repeating: 1, count: 32))
    let spliced = other.prefix(52) + OnionFixtures.live.dropFirst(52)

    #expect(try reason(String(spliced)) == .notAV3Address)
  }

  @Test("an empty entry, from a doubled or a trailing comma, is refused")
  func emptyEntry() throws {
    let live = OnionFixtures.live
    let spare = OnionFixtures.spare
    for raw in [",", "\(live),", ",\(live)", "\(live),,\(spare)", "\(live), ,\(spare)"] {
      #expect(try reason(raw) == .emptyEntry, "\(raw.prefix(6))")
    }
  }

  @Test("a repeated address is refused")
  func repeated() throws {
    #expect(try reason("\(OnionFixtures.live),\(OnionFixtures.live)") == .duplicate)
  }

  @Test("a refusal and the printed list name no address")
  func namesNoAddress() {
    let error = try? OnionHosts.parse("\(OnionFixtures.live)x")
    #expect(error == nil)
    do {
      _ = try OnionHosts.parse("\(OnionFixtures.live)x")
    } catch let error as InvalidOnionHostsError {
      #expect(!error.description.contains(OnionFixtures.live.prefix(20)))
    } catch {
      Issue.record("another error")
    }
    #expect(OnionFixtures.hosts.description == "OnionHosts(count=2)")
    #expect(!String(reflecting: OnionFixtures.hosts).contains(OnionFixtures.live.prefix(20)))
    var dumped = ""
    dump(OnionFixtures.hosts, to: &dumped)
    #expect(!dumped.contains(OnionFixtures.live.prefix(20)))
  }

  // MARK: What a build's Info.plist carries

  @Test("a valid list is read in order")
  func infoList() {
    let info: [String: Any] = [OnionHosts.infoKey: "\(OnionFixtures.live),\(OnionFixtures.spare)"]

    #expect(OnionHosts.from(info: info).hosts == [OnionFixtures.live, OnionFixtures.spare])
  }

  @Test("an empty, missing or unexpanded list is no host")
  func infoNoList() {
    #expect(OnionHosts.from(info: [OnionHosts.infoKey: ""]).isEmpty)
    #expect(OnionHosts.from(info: [:]).isEmpty)
    #expect(OnionHosts.from(info: nil).isEmpty)
    #expect(OnionHosts.from(info: [OnionHosts.infoKey: "$(MEDIATOR_ONION_HOSTS)"]).isEmpty)
    #expect(OnionHosts.from(info: [OnionHosts.infoKey: 7]).isEmpty)
  }

  @Test("a list that does not parse degrades to no host and does not throw")
  func infoBadList() {
    for raw in [
      "not-an-onion-address", "\(OnionFixtures.live),",
      "\(OnionFixtures.live),\(OnionFixtures.live)",
    ] {
      #expect(OnionHosts.from(info: [OnionHosts.infoKey: raw]) == .none, "\(raw.prefix(8))")
    }
  }

  // MARK: Onion names

  @Test("an onion name is any name under onion, in any case, with or without a trailing dot")
  func onionNames() {
    for name in [
      "x.onion", "X.ONION", OnionFixtures.live, "a.b.onion", "x.onion.", "onion", "ONION.",
    ] {
      #expect(OnionHosts.isOnionName(name), "\(name.prefix(12))")
    }
    for name in [
      "onion.example", "myonion", "example.com", "notonion", "x.onions", "", "mediator.nyxchat.co",
      "x.onion\u{301}",
    ] {
      #expect(!OnionHosts.isOnionName(name), "\(name)")
    }
  }
}
