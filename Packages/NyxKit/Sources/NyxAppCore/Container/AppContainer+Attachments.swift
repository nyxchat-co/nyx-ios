import NyxAttachments
import NyxData
import NyxDesignSystem
import NyxDomain
import NyxFoundation
import NyxNetwork
import NyxPersistence
import NyxProtocol
import NyxPush
import NyxPushCore
import NyxWhistle

/// Attachments and their transfers, the storage settings and the viewing, playing and
/// exporting of attachments.
extension AppContainer {
  var attachmentFileStore: AttachmentFileStore {
    single {
      AttachmentFileStore(attachmentStore: { [unowned self] in try session().attachmentStore })
    }
  }
  var capturedFrames: CapturedFrames {
    single { CapturedFrames(mediaQuality: mediaQualityRepository) }
  }
  var cameraVideos: CameraVideos { single { CameraVideos(files: attachmentFileStore) } }
  /// The copies of the attach sheet's picks: the picked items' sources, the pickers' staging's,
  /// and the app lock's, the start's and the logout's to empty.
  var pickedFiles: PickedFiles {
    single { PickedFiles(baseDirectory: platform.applicationSupportDirectory) }
  }
  /// The attach sheet's pick staging, which the pickers stage through and the chat's view model
  /// hands back what it no longer holds to.
  @MainActor var pickStaging: SystemPickStaging {
    single { SystemPickStaging(files: pickedFiles) }
  }
  /// The chat mic's grant.
  @MainActor var microphonePermission: SystemMicrophonePermission {
    single { SystemMicrophonePermission() }
  }
  /// The sources an item is prepared from: the camera's frames and videos, and the attach sheet's
  /// picks.
  var attachmentSources: CapturedFrameSources {
    single {
      CapturedFrameSources(provider: pickedFiles, frames: capturedFrames, videos: cameraVideos)
    }
  }
  /// The photo editor's way to a pending photo and back, over the same sources.
  var photoEditor: PhotoEditorImages {
    single { PhotoEditorImages(sources: attachmentSources) }
  }
  var pickedSourceInspector: PickedSourceInspector {
    single {
      PickedSourceInspector(
        sources: attachmentSources, probe: TranscoderVideoLength(transcoder: videoTranscoder))
    }
  }
  /// The transcoder of the camera's recordings and of the picked videos.
  var videoTranscoder: AVFoundationVideoTranscoder {
    single {
      let picks = pickedFiles
      return AVFoundationVideoTranscoder(resolvePick: { picks.fileURL(for: $0) })
    }
  }
  var blobUrlPolicy: BlobUrlPolicy {
    single { BlobUrlPolicy(originConfig: mediatorOrigin) }
  }
  var blobHttpClient: BlobHttpClient {
    single { BlobHttpClient(policy: blobUrlPolicy, gate: clearnetGate) }
  }
  /// The bytes of the main account's blobs, on the route the person chose.
  var routedBlobTransfers: RoutedBlobTransfers {
    single {
      RoutedBlobTransfers(
        route: mediatorRouteStore, clearnet: blobHttpClient, onionRoute: mainOnionRoute,
        onionHosts: platform.onionHosts,
        foreground: { [visibility = platform.visibility] in visibility.isVisible() })
    }
  }
  var blobControl: BlobControl {
    single { BlobControl(controlClient: mediatorControlClient) }
  }
  var tappedDownloads: TappedDownloads { single { TappedDownloads() } }
  var transferFailures: TransferFailures { single { TransferFailures() } }
  /// The one queue of the whistle blobs' deletes, which the transfers and the incoming attachments
  /// share, as Android's singleton.
  var whistleBlobDeletes: WhistleBlobDeletes {
    single {
      WhistleBlobDeletes(
        session: appLockObserver, store: { [unowned self] in try session().transferStore },
        lanes: { [unowned self] in whistleBlobLanes }, control: accountLinks,
        threads: whistleThreads,
        isUp: { [links = accountLinks] in links.isUp($0) },
        awaitUp: { [links = accountLinks] did in
          await links.awaitUpForTurn(did, timeout: WhistleTransfers.linkWait)
        },
        giveUp: { [links = accountLinks, tor = torController] did in
          // Links left dialling through an outage would all come up as Tor returns
          if tor.status != .ready { links.giveUp(did) }
        },
        maximum: { [anonymity = maximumAnonymity] in anonymity.isOn }, turns: whistleTurns,
        visible: { [visibility = whistleVisibility] in visibility.isVisible() },
        stops: { [visibility = whistleVisibility] in visibility.stops })
    }
  }
  /// The chats whose account has a link of its own, as the whistle lane and its deletes read them.
  var whistleThreads: WhistleThreadsImpl {
    single {
      WhistleThreadsImpl(
        conversationStore: { [unowned self] in try session().conversationStore },
        mailboxStore: { [unowned self] in try session().mailboxStore })
    }
  }
  /// The one line of turns of the whistle lane's transfers and blob deletes.
  var whistleTurns: ChatTurns { single { ChatTurns() } }
  /// The blob lanes of the whistle threads: the grants on each account's own link, the bytes
  /// through Tor to the mediator's onion relay.
  var whistleBlobLanes: TorWhistleBlobLanes {
    single {
      TorWhistleBlobLanes(
        threads: whistleThreads,
        control: accountLinks, torHttp: torHttp, onionHosts: platform.onionHosts,
        foreground: { [visibility = platform.visibility] in visibility.isVisible() },
        firstWriteHeld: { [unowned self] in await session().firstWriteWait.holds($0) },
        // A device that cannot tell counts as linked: a blob left to expire costs nothing
        leavesBlobs: { [unowned self] in
          !((try? await session().deviceDirectory.isMain()) ?? false)
        })
    }
  }
  /// The runner of the whistle lane, beside the main account's: its passes run in the foreground
  /// only and count a stalled pass only while Tor is ready.
  var whistleTransferRunner: TransferRunner {
    single {
      TransferRunner(
        session: appLockObserver, store: { [unowned self] in try session().transferStore },
        preparer: { [unowned self] in try session().itemPreparer },
        uploader: { [unowned self] in try session().itemUploader },
        dispatch: { [unowned self] in try session().messageRepository },
        webSocketRepository: { [unowned self] in webSocketRepository },
        downloads: { [unowned self] in try session().downloadStore },
        downloader: { [unowned self] in try session().itemDownloader },
        tapped: tappedDownloads, failures: transferFailures, lane: .whistle,
        networkReady: { [tor = torController] in tor.status == .ready },
        linkReady: { [threads = whistleThreads, links = accountLinks] conversationId in
          // A chat that is closed or cannot be read is left to the pass, which says why
          guard let thread = try? await threads.thread(conversationId: conversationId),
            thread.isOpen
          else { return true }
          return await links.awaitUpForTurn(thread.whistleDid, timeout: WhistleTransfers.linkWait)
        })
    }
  }
  var whistleTransfers: WhistleTransfers {
    single {
      WhistleTransfers(
        runner: { [unowned self] in whistleTransferRunner }, session: appLockObserver,
        visibility: whistleVisibility, control: accountLinks,
        isUp: { [links = accountLinks] in links.isUp($0) },
        awaitUp: { [links = accountLinks] did in
          await links.awaitUp(did, timeout: WhistleTransfers.linkWait)
        },
        awaitUpInTurn: { [links = accountLinks] did in
          await links.awaitUpForTurn(did, timeout: WhistleTransfers.linkWait)
        },
        giveUp: { [links = accountLinks] in links.giveUp($0) },
        writesNothing: { [unowned self] in await session().firstWriteWait.holds($0) },
        threads: whistleThreads,
        maximum: { [anonymity = maximumAnonymity] in anonymity.isOn },
        mainSending: { [unowned self] in await transferRunner.hasUnsent() },
        turns: whistleTurns, tor: torController)
    }
  }
  var autoDownloads: AutoDownloads {
    single {
      AutoDownloads(
        session: appLockObserver, store: { [unowned self] in try session().downloadStore },
        downloader: { [unowned self] in try session().itemDownloader },
        policy: AutoDownloadPolicy(
          settings: autoDownloadSettingsRepository,
          counts: AutoDownloadCounts(preferences: autoDownloadPreferences, clock: SystemClock())),
        tapped: tappedDownloads, conditions: PlatformDownloadConditions(),
        webSocketRepository: webSocketRepository)
    }
  }
  var transferRunner: TransferRunner {
    single {
      TransferRunner(
        session: appLockObserver, store: { [unowned self] in try session().transferStore },
        preparer: { [unowned self] in try session().itemPreparer },
        uploader: { [unowned self] in try session().itemUploader },
        dispatch: { [unowned self] in try session().messageRepository },
        webSocketRepository: { [unowned self] in webSocketRepository },
        downloads: { [unowned self] in try session().downloadStore },
        downloader: { [unowned self] in try session().itemDownloader },
        tapped: tappedDownloads, failures: transferFailures,
        // While all chats go through Tor, a pass that spent its tries with Tor not ready is not
        // counted among the stalled ones
        networkReady: { [route = mediatorRouteStore, tor = torController] in
          !route.isTor || tor.status == .ready
        },
        // A turn that dials another account right behind an upload would tie the two together
        usedNetwork: { [turns = whistleTurns] in turns.owe() })
    }
  }
  public var transferManager: TransferManager {
    single {
      TransferManager(
        scheduler: transferScheduler, runner: { [unowned self] in transferRunner },
        store: { [unowned self] in try session().transferStore },
        downloads: { [unowned self] in try session().downloadStore },
        autoDownloads: { [unowned self] in autoDownloads }, tapped: tappedDownloads,
        grants: { [unowned self] in blobControl },
        blobDeletes: { [unowned self] in whistleBlobDeletes }, files: attachmentFileStore,
        exports: exportDirectory, sources: attachmentSources, failures: transferFailures,
        session: appLockObserver, webSocketRepository: webSocketRepository,
        foregroundStarts: platform.visibility,
        levels: maximumAnonymity.observe(),
        whistleTransfers: { [unowned self] in whistleTransfers },
        whistleLanes: { [unowned self] in whistleBlobLanes })
    }
  }
  var transferJob: TransferJob {
    single {
      TransferJob(
        session: appLockObserver, runner: { [unowned self] in transferRunner },
        manager: { [unowned self] in transferManager },
        store: { [unowned self] in try session().transferStore })
    }
  }
  /// The queued work's and the retries' launch handler (`BGProcessingTask`).
  public var transferWorker: TransferWorker {
    single {
      TransferWorker(
        transferJob: { [unowned self] in transferJob },
        manager: { [unowned self] in transferManager })
    }
  }
  /// The upload's and the download's launch handler (`BGContinuedProcessingTask`).
  public var userTransferJobService: UserTransferJobService {
    single {
      UserTransferJobService(transferJob: { [unowned self] in transferJob }, worker: transferWorker)
    }
  }
  var transferScheduler: PlatformTransferScheduler {
    single {
      PlatformTransferScheduler(
        worker: transferWorker,
        preparation: PrepareService(
          transferJob: { [unowned self] in transferJob },
          transferRunner: { [unowned self] in transferRunner },
          manager: { [unowned self] in transferManager }, visibility: platform.visibility))
    }
  }

  // MARK: - Storage

  /// The storage settings and the backup reminder's, in a plain preferences file the background
  /// auto-delete reads before there is a session and the reminder is planned without one.
  var storageSettings: StoragePreferences { platform.storageSettings }
  var systemClock: SystemClock { SystemClock() }
  /// The phone's free and total space, for the low-space banner.
  var freeSpace: DataPartitionSpace { single { DataPartitionSpace() } }
  /// The daily auto-delete on `BGTaskScheduler`, which also plans the backup reminder.
  var storageWorkScheduler: BackgroundStorageWorkScheduler {
    single {
      BackgroundStorageWorkScheduler(settings: storageSettings, reminder: backupReminderPlanner)
    }
  }
  /// The backup reminder as a notification of its own, which never asks for the permission.
  var backupReminderNotifier: BackupReminderNotifierImpl {
    single { BackupReminderNotifierImpl(center: platform.notificationCenter) }
  }
  /// The backup reminder's plan, one at a time, over the plain settings: it reads no key and opens
  /// no database, so it runs while the app is locked.
  var backupReminderPlanner: BackupReminderPlanner {
    single {
      BackupReminderPlanner(
        plan: RunBackupReminderUseCase(
          settings: storageSettings, clock: systemClock, notifier: backupReminderNotifier))
    }
  }
  var markBackupOutdated: MarkBackupOutdatedUseCase {
    MarkBackupOutdatedUseCase(
      settings: storageSettings, clock: systemClock, planner: backupReminderPlanner)
  }
  /// The one request a tap on the backup reminder leaves for the signed-in shell, in memory.
  public var pendingBackupRequestStore: PendingBackupRequestStore {
    single { PendingBackupRequestStore() }
  }
  /// The auto-delete pass, over the session's repository, built when a run first needs it: a task
  /// launched in a process nobody unlocked builds nothing that reaches the database.
  var autoDeleteJob: AutoDeleteJob {
    single {
      AutoDeleteJob(
        session: appLockObserver,
        runAutoDelete: { [unowned self] in
          RunAutoDeleteUseCase(
            settings: storageSettings, repository: try session().storageRepository,
            clock: systemClock)
        })
    }
  }
  /// The launch handler of the auto-delete task (`BGProcessingTask`).
  public var autoDeleteWorker: AutoDeleteWorker {
    single {
      AutoDeleteWorker(
        job: { [unowned self] in autoDeleteJob }, scheduler: storageWorkScheduler)
    }
  }
  /// What the signed-in shell starts once the PIN is in: the schedule, and a pass that is due once
  /// Navia has opened.
  /// The lifetimes of messages while the app is unlocked: the expiry sweep and the view-once
  /// clean-up. Building it reaches no database; the repository is the session's, resolved when
  /// the work starts.
  var runMessageExpiryUseCase: RunMessageExpiryUseCase {
    single {
      RunMessageExpiryUseCase(
        session: authenticationStateManager, usable: appLockObserver,
        lifetimes: { [unowned self] in try session().messageLifetimeRepository },
        visibility: platform.visibility, clock: systemClock)
    }
  }

  /// The scheduled sends while the app is unlocked: each one at its time, and what came due while
  /// the app was closed once it opens. Building it reaches no database.
  var runScheduledSendUseCase: RunScheduledSendUseCase {
    single {
      RunScheduledSendUseCase(
        session: authenticationStateManager, usable: appLockObserver,
        scheduled: { [unowned self] in try session().scheduledMessageRepository },
        sendDue: sendDueScheduledMessagesUseCase, visibility: platform.visibility,
        clock: systemClock)
    }
  }

  /// The system's notifications for the reminders on notes: nothing of them leaves the phone.
  var noteReminderScheduler: NoteReminderSchedulerImpl {
    single { NoteReminderSchedulerImpl(center: platform.notificationCenter) }
  }

  /// The reminders of notes while the app is unlocked: the notifications follow the stored
  /// reminders. Building it reaches no database.
  var runNoteRemindersUseCase: RunNoteRemindersUseCase {
    single {
      RunNoteRemindersUseCase(
        session: authenticationStateManager, usable: appLockObserver,
        reminders: { [unowned self] in try session().noteReminderRepository },
        scheduler: noteReminderScheduler, visibility: platform.visibility,
        prompter: notificationPermissionRequester, clock: systemClock)
    }
  }

  /// One pass over the scheduled messages that are due, and "Send now".
  var sendDueScheduledMessagesUseCase: SendDueScheduledMessagesUseCase {
    single {
      SendDueScheduledMessagesUseCase(
        session: appLockObserver,
        scheduled: { [unowned self] in try session().scheduledMessageRepository },
        clock: systemClock,
        spread: { [unowned self] chats in await session().spreadChats(chats) })
    }
  }

  var startStorageWorkUseCase: StartStorageWorkUseCase {
    single {
      StartStorageWorkUseCase(
        reminder: storageSettings, storage: storageSettings, clock: systemClock,
        scheduler: storageWorkScheduler, session: authenticationStateManager,
        autoDelete: autoDeleteJob)
    }
  }

  // MARK: - Viewing, playing and exporting attachments

  /// The decoded images of the app: the image loader's, and the app lock's to empty.
  var attachmentMemoryCache: AttachmentMemoryCache { single { AttachmentMemoryCache() } }
  /// The exported copies of the app: the exporter's, the transfers' and the app lock's.
  var exportDirectory: ExportDirectory { single { ExportDirectory() } }
  var attachmentViewStore: AttachmentViewStore {
    single {
      AttachmentViewStore(
        attachmentStore: { [unowned self] in try session().attachmentStore },
        messageStore: { [unowned self] in try session().messageStore },
        conversationStore: { [unowned self] in try session().conversationStore },
        accountStore: { [unowned self] in try session().accountStore },
        fileStore: { [unowned self] in attachmentFileStore },
        drafts: { [unowned self] in voiceDrafts }, session: appLockObserver)
    }
  }
  /// The attachment tiles' and the viewer's image loader (S12.7, S12.8).
  public var attachmentImageLoader: AttachmentImageLoader {
    single {
      AttachmentImageLoader(
        store: attachmentViewStore, memoryCache: attachmentMemoryCache,
        decoder: HardenedImageDecoder(), displayLongSide: platform.displayLongSide)
    }
  }
  @MainActor var attachmentPlayerFactory: AttachmentPlayerFactory {
    single { AttachmentPlayerFactory(store: attachmentViewStore, players: attachmentPlayers) }
  }
  /// The voice notes' and the videos' players (S12.7, S12.8).
  @MainActor public var attachmentPlaybackRepository: AttachmentPlaybackRepositoryImpl {
    single {
      AttachmentPlaybackRepositoryImpl(factory: attachmentPlayerFactory, players: attachmentPlayers)
    }
  }
  /// The export menu's copies (S12.7).
  public var attachmentExportRepository: AttachmentExportRepositoryImpl {
    single {
      AttachmentExportRepositoryImpl(
        exporter: AttachmentExporter(
          store: attachmentViewStore,
          messageStore: { [unowned self] in try session().messageStore },
          conversationStore: { [unowned self] in try session().conversationStore },
          directory: exportDirectory))
    }
  }
  /// The screens' export launcher (S12.7, S12.8), over the export menu's copies and the export
  /// directory, presenting over the key window.
  @MainActor public var attachmentExportLauncher: ExportLauncher {
    single {
      ExportLauncher(
        exports: attachmentExportRepository, directory: exportDirectory,
        players: attachmentPlayers, host: { PresentationSettle.keyWindowRoot() })
    }
  }
  var transferLockCleanup: TransferLockCleanup {
    single {
      TransferLockCleanup(
        transferManager: { [unowned self] in transferManager },
        players: { [unowned self] in attachmentPlayers },
        imageCache: { [unowned self] in
          ImageCachesCleanup(caches: [attachmentMemoryCache, orgLogoCache])
        },
        voiceDrafts: { [unowned self] in voiceDrafts },
        voiceRecorder: { [unowned self] in voiceRecorder },
        exportPlayer: { [unowned self] in attachmentExportLauncher },
        exports: { [unowned self] in exportDirectory })
    }
  }
  var voiceRecorder: VoiceRecorder {
    single { VoiceRecorder(files: attachmentFileStore, microphone: SystemMicrophoneAccess()) }
  }
  var voiceDrafts: VoiceDrafts {
    single { VoiceDrafts(files: attachmentFileStore, authentication: authenticationStateManager) }
  }
  var voiceRecordingRepository: VoiceRecordingRepositoryImpl {
    single { VoiceRecordingRepositoryImpl(recorder: voiceRecorder, drafts: voiceDrafts) }
  }
}
