import NyxL10n
import NyxShareCore
import UIKit
import UniformTypeIdentifiers
import os

/// The share extension: what "Share to Nyx" does inside the other app's share sheet. It copies
/// what was shared into the app group (`ShareInbox`) and opens the app, which takes the staged share
/// once the session is signed in (`StagedShareIntake`). Where the system does not open it, a generic
/// notification (`ShareHandoff`) and one message ask the user to.
///
/// Thin by design. `ShareItemParser` decides what each item is, `ShareInbox` copies and validates;
/// this class loads the files from the providers and shows the result. It never touches a key, a
/// database row, Navia or the app's private files: it links NyxShareCore and NyxL10n only
/// (`ShareExtensionKeyFreeTests`). No name, path or text reaches a log.
final class ShareViewController: UIViewController {
  private let log = Logger(subsystem: "com.nyx.nyxchat.ShareExtension", category: "share")
  private let spinner = UIActivityIndicatorView(style: .large)
  private let message = UILabel()
  private let navigationBar = UINavigationBar()
  private lazy var doneButton = UIBarButtonItem(
    barButtonSystemItem: .done, target: self, action: #selector(finish))
  private var outcome: Outcome?
  private var hasStarted = false
  /// Blank over the whole view while the extension is not active, so the app switcher's snapshot
  /// shows nothing of the share.
  private let cover = UIView()
  nonisolated(unsafe) private var coverObservers: [any NSObjectProtocol] = []

  private enum Outcome {
    case staged
    case failed
  }

  override func viewDidLoad() {
    super.viewDidLoad()
    view.backgroundColor = .systemBackground
    configureNavigationBar()
    configureMessage()
    spinner.translatesAutoresizingMaskIntoConstraints = false
    spinner.startAnimating()
    view.addSubview(spinner)
    NSLayoutConstraint.activate([
      spinner.centerXAnchor.constraint(equalTo: view.centerXAnchor),
      spinner.centerYAnchor.constraint(equalTo: view.centerYAnchor),
    ])
    configureCover()
  }

  /// Not before the view is on screen: the app is opened through its window.
  override func viewDidAppear(_ animated: Bool) {
    super.viewDidAppear(animated)
    guard !hasStarted else { return }
    hasStarted = true
    Task { @MainActor in
      guard await stage() == .staged else {
        show(.failed, message: .shareErrorCannotShare)
        return
      }
      if await openApp() {
        extensionContext?.completeRequest(returningItems: nil)
        return
      }
      let handoff = ShareHandoff()
      await handoff.announce()
      show(.staged, message: await handoff.stagedMessage())
    }
  }

  /// Opens Nyx and says whether the system did. An extension has no supported way to open its own
  /// app, so this goes through the application object at the end of the responder chain. The link is
  /// opened as a Universal Link only, so it never falls back to the browser.
  private func openApp() async -> Bool {
    var responder: UIResponder? = self
    while let current = responder {
      if let application = current as? UIApplication {
        return await application.open(ShareHandoff.appLink, options: [.universalLinksOnly: true])
      }
      responder = current.next
    }
    return false
  }

  deinit {
    for observer in coverObservers { NotificationCenter.default.removeObserver(observer) }
  }

  // MARK: - Views

  private func configureNavigationBar() {
    navigationBar.translatesAutoresizingMaskIntoConstraints = false
    let item = UINavigationItem(title: "")
    // The system's own, localized "Done", which waits for the copy: finishing the request ends the
    // extension's process, so a tap while files are still being copied would lose the share
    doneButton.isEnabled = false
    item.rightBarButtonItem = doneButton
    navigationBar.setItems([item], animated: false)
    view.addSubview(navigationBar)
    NSLayoutConstraint.activate([
      navigationBar.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
      navigationBar.leadingAnchor.constraint(equalTo: view.leadingAnchor),
      navigationBar.trailingAnchor.constraint(equalTo: view.trailingAnchor),
    ])
  }

  /// Covers the view from the moment the host app resigns active until it is active again: the
  /// extension's own lifecycle, since the `UIApplication` and `UIScene` notifications are not
  /// delivered to an extension.
  private func configureCover() {
    cover.translatesAutoresizingMaskIntoConstraints = false
    cover.backgroundColor = .systemBackground
    cover.isHidden = true
    cover.accessibilityElementsHidden = true
    view.addSubview(cover)
    NSLayoutConstraint.activate([
      cover.topAnchor.constraint(equalTo: view.topAnchor),
      cover.bottomAnchor.constraint(equalTo: view.bottomAnchor),
      cover.leadingAnchor.constraint(equalTo: view.leadingAnchor),
      cover.trailingAnchor.constraint(equalTo: view.trailingAnchor),
    ])
    let center = NotificationCenter.default
    let resigning = [NSNotification.Name.NSExtensionHostWillResignActive]
    let activating = [NSNotification.Name.NSExtensionHostDidBecomeActive]
    coverObservers =
      resigning.map { name in
        center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
          MainActor.assumeIsolated { self?.cover.isHidden = false }
        }
      }
      + activating.map { name in
        center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
          MainActor.assumeIsolated { self?.cover.isHidden = true }
        }
      }
  }

  private func configureMessage() {
    message.translatesAutoresizingMaskIntoConstraints = false
    message.numberOfLines = 0
    message.textAlignment = .center
    message.font = .preferredFont(forTextStyle: .body)
    message.adjustsFontForContentSizeCategory = true
    message.textColor = .label
    message.isHidden = true
    view.addSubview(message)
    NSLayoutConstraint.activate([
      message.centerYAnchor.constraint(equalTo: view.centerYAnchor),
      message.leadingAnchor.constraint(equalTo: view.layoutMarginsGuide.leadingAnchor),
      message.trailingAnchor.constraint(equalTo: view.layoutMarginsGuide.trailingAnchor),
    ])
  }

  private func show(_ outcome: Outcome, message text: L10nKey) {
    self.outcome = outcome
    spinner.stopAnimating()
    doneButton.isEnabled = true
    message.text = L10n.string(text)
    message.isHidden = false
    UIAccessibility.post(notification: .announcement, argument: message.text)
  }

  @objc private func finish() {
    switch outcome {
    case .staged:
      extensionContext?.completeRequest(returningItems: nil)
    case .failed, nil:
      extensionContext?.cancelRequest(withError: CocoaError(.userCancelled))
    }
  }

  // MARK: - Staging

  /// Copies what the host app shared into the inbox, one batch.
  private func stage() async -> Outcome {
    let providers =
      (extensionContext?.inputItems as? [NSExtensionItem] ?? []).flatMap { $0.attachments ?? [] }
    let steps = ShareItemParser.plan(
      providers.map {
        ShareProviderInfo(types: $0.registeredContentTypes, suggestedName: $0.suggestedName)
      })
    guard !steps.isEmpty, let inbox = ShareInbox.appGroup() else { return .failed }
    let batch: ShareInbox.Batch
    do {
      batch = try inbox.beginBatch()
    } catch {
      log.error("Share not begun")
      return .failed
    }
    var texts: [String] = []
    var complete = true
    for step in steps {
      switch step {
      case .file(let index, let type, let route, let name):
        if await !copy(providers[index], as: type, route: route, name: name, into: batch) {
          complete = false
        }
      case .text(let index):
        if let text = await string(of: providers[index]) {
          texts.append(text)
        } else {
          complete = false
        }
      case .link(let index):
        if let link = await link(of: providers[index]) {
          texts.append(link)
        } else {
          complete = false
        }
      }
    }
    // A share that lost an item is refused whole, so nothing goes missing without a word
    guard complete else {
      batch.abort()
      return .failed
    }
    let text = ShareItemParser.text(from: texts)
    do {
      return try batch.commit(text: text) ? .staged : .failed
    } catch {
      log.error("Share not published")
      return .failed
    }
  }

  /// Copies the provider's file inside the handler, where it still exists: the system deletes it
  /// once the handler returns. Nothing is opened in place.
  private func copy(
    _ provider: NSItemProvider, as type: UTType, route: ShareManifest.Route, name: String?,
    into batch: ShareInbox.Batch
  ) async -> Bool {
    let log = log
    return await withCheckedContinuation { (continuation: CheckedContinuation<Bool, Never>) in
      _ = provider.loadFileRepresentation(for: type, openInPlace: false) { url, _, _ in
        guard let url else {
          continuation.resume(returning: false)
          return
        }
        do {
          try batch.add(
            file: url, route: route, name: name, mediaType: type.preferredMIMEType)
          continuation.resume(returning: true)
        } catch {
          log.error("A file was not staged")
          continuation.resume(returning: false)
        }
      }
    }
  }

  /// The provider's plain text. A UTF-8 or generic plain text file is read as much as the share
  /// can keep (`ShareItemParser.text(inFileAt:)`): a text of megabytes is never held whole in the
  /// extension, whose memory is small. A file that is no UTF-8, or whose type says UTF-16, goes
  /// through the system's own reader only while it is small enough to hold; a bigger one is no
  /// text this share reads. Rich text goes through the system's reader.
  private func string(of provider: NSItemProvider) async -> String? {
    guard let type = provider.registeredContentTypes.first(where: { $0.conforms(to: .plainText) })
    else { return await object(of: provider) }
    let (text, small) = await boundedText(
      of: provider, as: type, readsUTF8: type == .plainText || type == .utf8PlainText)
    if let text { return text }
    return small ? await object(of: provider) : nil
  }

  private func object(of provider: NSItemProvider) async -> String? {
    await withCheckedContinuation { (continuation: CheckedContinuation<String?, Never>) in
      _ = provider.loadObject(ofClass: String.self) { value, _ in
        continuation.resume(returning: value)
      }
    }
  }

  /// The start of the text of `type`, read inside the handler, where its file still exists, as
  /// UTF-8 when `readsUTF8`, and whether that file is small enough for the system's reader.
  private func boundedText(of provider: NSItemProvider, as type: UTType, readsUTF8: Bool) async -> (
    text: String?, small: Bool
  ) {
    await withCheckedContinuation { continuation in
      _ = provider.loadFileRepresentation(for: type, openInPlace: false) { url, _, _ in
        guard let url else {
          continuation.resume(returning: (nil, false))
          return
        }
        let size = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? .max
        continuation.resume(
          returning: (
            readsUTF8 ? ShareItemParser.text(inFileAt: url) : nil,
            size <= ShareLimits.maxTextBytes * 4
          ))
      }
    }
  }

  /// The link's text, for a web link only: a file URL names a path of the sender's choosing.
  private func link(of provider: NSItemProvider) async -> String? {
    let url = await withCheckedContinuation { (continuation: CheckedContinuation<URL?, Never>) in
      _ = provider.loadObject(ofClass: URL.self) { value, _ in
        continuation.resume(returning: value)
      }
    }
    guard let url, !url.isFileURL else { return nil }
    return url.absoluteString
  }
}
