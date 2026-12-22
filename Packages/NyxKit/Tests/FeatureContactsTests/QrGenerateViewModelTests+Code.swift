import NyxDomain
import NyxFoundation
import Testing
import os

@testable import FeatureContacts

/// The one-time word code beside the QR code.
extension QrGenerateViewModelTests {
  nonisolated static let words = ["arm", "bird", "cat", "dog", "egg", "fox", "gun", "hat"]

  @Test("the QR code and a word code are made together")
  func generatesQrAndCode() async {
    fixture.invites.stub {
      $0.createInviteCode = { .success(InviteCode(nonce: "code-1", words: Self.words)) }
    }

    let viewModel = await fixture.appearedViewModel()

    let state = viewModel.state
    #expect(state.qrCodeImage === QrGenerateFixture.image)
    #expect(state.wordCode == Self.words)
    #expect(state.codeNonce == "code-1")
    #expect(!state.codeFailed)
    #expect(fixture.invites.calls == [.createInviteCode])
  }

  @Test("a refresh revokes the code shown last before it makes the next, and opening revokes none")
  func refreshRevokesPreviousCode() async {
    let made = OSAllocatedUnfairLock(initialState: 0)
    fixture.invites.stub {
      $0.createInviteCode = {
        let number = made.withLock { value -> Int in
          value += 1
          return value
        }
        return .success(InviteCode(nonce: "code-\(number)", words: Self.words))
      }
    }
    let viewModel = await fixture.appearedViewModel()

    viewModel.onRefreshCode()
    await fixture.settle(viewModel)

    #expect(viewModel.state.codeNonce == "code-2")
    #expect(
      fixture.invites.calls == [.createInviteCode, .revokeShownInviteCode, .createInviteCode])
  }

  @Test("a code that cannot be made leaves no words and says so")
  func failedCode() async {
    fixture.invites.stub {
      $0.createInviteCode = { .error(AppError.generalError(message: "no slot")) }
    }

    let viewModel = await fixture.appearedViewModel()

    let state = viewModel.state
    #expect(state.wordCode.isEmpty)
    #expect(state.codeNonce == nil)
    #expect(state.codeFailed)
    #expect(state.qrCodeImage === QrGenerateFixture.image)
  }

  @Test("at the limit of live codes the line says to try later and nothing spins")
  func limitedCode() async {
    fixture.invites.stub {
      $0.createInviteCode = {
        .error(AppError.generalError(message: "limit", cause: InviteCodeLimitError()))
      }
    }

    let viewModel = await fixture.appearedViewModel()

    let state = viewModel.state
    #expect(state.codeLimited)
    #expect(!state.codeFailed)
    #expect(!state.isGeneratingCode)
    #expect(state.wordCode.isEmpty)
  }

  @Test("a refresh revokes the code shown last even when the QR code cannot be made")
  func refreshRevokesWhenTheQrCodeFails() async {
    fixture.invites.stub {
      $0.createInviteCode = { .success(InviteCode(nonce: "code-1", words: Self.words)) }
    }
    let viewModel = await fixture.appearedViewModel()
    fixture.generateInviteQrCode.stub(.needsConnection)

    viewModel.onRefreshCode()
    await fixture.settle(viewModel)

    #expect(fixture.invites.calls == [.createInviteCode, .revokeShownInviteCode])
  }

  @Test("a refresh while a code is being made does nothing")
  func refreshWhileGenerating() async {
    fixture.invites.stub {
      $0.createInviteCode = { .success(InviteCode(nonce: "code-1", words: Self.words)) }
    }
    let viewModel = await fixture.appearedViewModel()

    viewModel.onRefreshCode()
    viewModel.onRefreshCode()
    await fixture.settle(viewModel)

    #expect(
      fixture.invites.calls == [.createInviteCode, .revokeShownInviteCode, .createInviteCode])
  }
}
