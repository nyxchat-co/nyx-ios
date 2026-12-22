import Foundation
import Testing

@testable import NyxAppCore

@Suite
struct TorDiagTransportTests {
  private static let host = "abcdefghijklmnop.onion"

  @Test("the challenge is the nonce as the mediator wrote it, its 16 bytes and the bits")
  func readsTheChallenge() throws {
    let nonce = Data((0..<16).map { UInt8($0) })
    let text = nonce.base64EncodedString().replacing("+", with: "-").replacing("/", with: "_")
      .replacing("=", with: "")
    let body = Data(#"{"nonce":"\#(text)","bits":20}"#.utf8)

    let challenge = try #require(TorDiagTransport.challenge(from: body))

    #expect(challenge.text == text)
    #expect(challenge.nonce == nonce)
    #expect(challenge.bits == 20)
  }

  @Test("a challenge with a short nonce, or more bits than the mediator asks, is refused")
  func refusesWhatIsOff() {
    #expect(TorDiagTransport.challenge(from: Data(#"{"nonce":"AAAA","bits":20}"#.utf8)) == nil)
    #expect(
      TorDiagTransport.challenge(
        from: Data(#"{"nonce":"AAAAAAAAAAAAAAAAAAAAAA","bits":29}"#.utf8)) == nil)
    #expect(TorDiagTransport.challenge(from: Data("[]".utf8)) == nil)
  }

  @Test("the report goes to its own id with the proof in Diag-Pow and nothing else of the phone")
  func buildsThePut() throws {
    let body = Data(repeating: 7, count: 8)

    let request = try TorDiagTransport.putRequest(
      host: Self.host, id: "7ZK3M9Q0AB", ciphertext: body, header: "nonce.1234")

    #expect(request.httpMethod == "PUT")
    #expect(request.url?.absoluteString == "http://\(Self.host)/diag/v1/reports/7ZK3M9Q0AB")
    #expect(request.httpBody == body)
    #expect(request.value(forHTTPHeaderField: "Diag-Pow") == "nonce.1234")
    #expect(request.allHTTPHeaderFields?.keys.sorted() == ["Content-Type", "Diag-Pow"])
  }

  @Test("the challenge is a plain GET on the same host")
  func buildsTheChallengeRequest() throws {
    let request = try TorDiagTransport.challengeRequest(host: Self.host)

    #expect(request.httpMethod == nil || request.httpMethod == "GET")
    #expect(request.url?.absoluteString == "http://\(Self.host)/diag/v1/challenge")
  }
}
