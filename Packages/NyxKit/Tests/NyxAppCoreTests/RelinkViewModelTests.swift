import NyxDomain
import NyxTestSupport
import Testing
import os

@testable import NyxAppCore

/// The question about devices linked before maximum: when it stands, and what its buttons do.
@MainActor
@Suite(.timeLimit(.minutes(1)))
struct RelinkViewModelTests {
  private let open = AsyncStream.makeStream(of: Bool.self)
  private let levels = AsyncStream.makeStream(of: PrivacyLevel.self)
  private let changing = AsyncStream.makeStream(of: Bool.self)
  private let relink = FakeRelinkService(
    RelinkNeed(devices: [RelinkDevice(id: "d1", name: "Tablet")]))
  private let unlinked = OSAllocatedUnfairLock(initialState: [[String]]())

  private func viewModel() -> RelinkViewModel {
    RelinkViewModel(
      sessionOpen: { [open] in open.stream }, levels: { [levels] in levels.stream },
      changing: { [changing] in changing.stream },
      unasked: { [relink] in try await relink.unasked() },
      keep: { [relink] in try await relink.keep($0) },
      unlink: { [unlinked] ids in unlinked.withLock { $0.append(ids) } },
      pinStepUp: PinStepUpTesting.stepUp())
  }

  private func waits(_ condition: @MainActor () -> Bool) async {
    #expect(await PinStepUpTesting.wait(until: condition))
  }

  @Test("it asks while the session is open and the level is not changing")
  func whenItAsks() async {
    let vm = viewModel()
    let observing = Task { await vm.observe() }
    defer { observing.cancel() }

    levels.continuation.yield(.maximum)
    #expect(vm.asked.isEmpty)
    open.continuation.yield(true)
    await waits { vm.asked.map(\.name) == ["Tablet"] }

    changing.continuation.yield(true)
    await waits { vm.asked.isEmpty }
    changing.continuation.yield(false)
    await waits { !vm.asked.isEmpty }

    open.continuation.yield(false)
    await waits { vm.asked.isEmpty }
  }

  @Test("a yes asks for the PIN, and a prompt closed changes nothing")
  func unlinkAsksForThePin() async {
    let vm = viewModel()
    let observing = Task { await vm.observe() }
    defer { observing.cancel() }
    open.continuation.yield(true)
    await waits { !vm.asked.isEmpty }

    vm.onUnlink()
    #expect(vm.stepUp.state != nil)
    vm.stepUp.dismiss()
    #expect(!vm.asked.isEmpty && unlinked.withLock { $0 }.isEmpty && relink.kept.isEmpty)

    vm.onUnlink()
    #expect(await PinStepUpTesting.pass(vm.stepUp))
    await waits { unlinked.withLock { $0 } == [["d1"]] }
    #expect(vm.asked.isEmpty)
  }

  @Test("Not now keeps the device and asks no more")
  func notNowKeeps() async {
    let vm = viewModel()
    let observing = Task { await vm.observe() }
    defer { observing.cancel() }
    open.continuation.yield(true)
    await waits { !vm.asked.isEmpty }

    vm.onKeep()

    #expect(vm.asked.isEmpty)
    await waits { relink.kept == ["d1"] }
    #expect(unlinked.withLock { $0 }.isEmpty)
  }
}
