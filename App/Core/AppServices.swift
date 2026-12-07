import Combine
import AppKit
import SwiftUI

/// Everything the app has to start once, started once.
///
/// This lived in `MainWindow.onAppear`: a SwiftUI view opened the hook socket,
/// the MCP control-plane socket and the extension-secret socket, wired the
/// permission notifications and the child-session launcher, and kicked off the
/// binary resolution and the CLI update check. Three of those were guarded
/// against running twice; the rest were not, so a second window (⌘N) re-ran
/// the image pruning, re-resolved every binary, re-asked every CLI for its
/// version and reassigned the runtime daemon's alive-sessions callback out
/// from under the first window.
///
/// One object, one `start`, and the guard is the object rather than a flag per
/// effect. `MainWindow` is left with selection and layout.
@MainActor
final class AppServices {
    static let shared = AppServices()

    private var hasStarted = false
    private var permissionWindow: PermissionApprovalWindow?
    /// The stores, once the app has them.
    ///
    /// Read by the menu bar's own commands, which are declared beside the
    /// scenes and so have no environment to take them from — a menu item that
    /// acts on the selected session needs the same stores the window uses, and
    /// this is the object that already owns the app-lifetime wiring.
    private(set) var projectStore: ProjectStore!
    private(set) var sessionStore: SessionStore!
    private(set) var settings: SettingsStore!
    private(set) var usage: UsageStore?

    private init() {}

    private var providerLifecycleObservation: AnyCancellable?
    private var dockBadge: DockBadge?
    private var activationObserver: NSObjectProtocol?
    private var economicsLifecycle: EconomicsLifecycle?
    private var companionObservation: AnyCancellable?
    private var companionUsageObservation: AnyCancellable?
    private var companionStatusObservation: AnyCancellable?
    private var companionUsageFilterObservation: AnyCancellable?
    private var companionReplyObservation: AnyCancellable?
    /// Delivers device replies one per session, re-checked at each step.
    private var companionReplies: CompanionReplyCoordinator?

    /// One notion of "seen", shared by the sidebar, the Attention Center, the
    /// Dock badge and the notification policy's visible-session filter.
    private func startAttention(projectStore: ProjectStore, sessionStore: SessionStore, settings: SettingsStore) {
        let sessions = sessionStore
        let center = AttentionStore.shared
        sessions.attentionCenter = center
        sessions.isDirectedByUncoilAuto = { id in
            !UncoilAutoConversationState.conversations(directing: id).isEmpty
        }
        center.onSessionRead = { [weak sessions] id in
            sessions?.acknowledge(id, origin: .center)
        }
        center.isSessionOnScreen = { [weak sessions, weak settings] id in
            guard let sessions, settings?.attention.acknowledge.mode == .onView else { return false }
            return sessions.visibleSessionIDs.contains(id)
        }
        let badge = DockBadge(
            sessions: sessions,
            prefs: { [weak settings] in settings?.notifications ?? NotificationPrefs() },
            projectOf: { [weak projectStore] id in
                projectStore?.sessions.first { $0.id == id }?.projectID
            },
            prefsChanged: settings.$notifications.map { _ in () }.eraseToAnyPublisher()
        )
        dockBadge = badge
        let companion = startCompanion(projectStore: projectStore, sessionStore: sessions, settings: settings)
        sessions.notificationSinks = [
            BannerSink(prefs: { [weak settings] in settings?.notifications ?? NotificationPrefs() }),
            DockBounceSink(),
            badge,
            companion,
        ]
        activationObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didBecomeActiveNotification,
            object: nil,
            queue: .main
        ) { [weak sessions] _ in
            MainActor.assumeIsolated { sessions?.applicationDidBecomeActive() }
        }
        badge.refresh()
    }

    /// The Watch & iPhone bridge: runs while its switch is on, never under a
    /// test runner or a UI-test launch, and is fed by its own sink so the same
    /// per-event channel switches decide what leaves the Mac.
    private func startCompanion(
        projectStore: ProjectStore,
        sessionStore: SessionStore,
        settings: SettingsStore
    ) -> CompanionSink {
        let bridge = CompanionBridge.shared
        let names: @MainActor (UUID?, UUID?) -> (project: String?, title: String?) = { [weak projectStore] projectID, sessionID in
            guard let projectStore else { return (nil, nil) }
            let record = sessionID.flatMap { id in projectStore.sessions.first { $0.id == id } }
            let project = (projectID ?? record?.projectID).flatMap { id in projectStore.projects.first { $0.id == id } }
            return (project?.name, record?.displayTitle)
        }
        bridge.redactDetails = { [weak settings] in settings?.companion.redactDetails ?? true }
        bridge.attentionSnapshot = { [weak sessionStore] redact in
            CompanionEventMapper.attention(
                statuses: sessionStore?.statuses ?? [:],
                describe: { names(nil, $0) },
                redact: redact
            )
        }
        bridge.unseenDoneSessions = { [weak sessionStore] in
            sessionStore.map { CompanionEventMapper.unseenDone($0.attentionLedger) } ?? []
        }
        bridge.runningSessions = { [weak sessionStore] in
            sessionStore?.statuses.values.filter(CompanionEventMapper.isWorking).count ?? 0
        }
        // A session starting, finishing or asking: watches holding a stream
        // get the new snapshot as a frame, deduplicated by the bridge.
        companionStatusObservation = sessionStore.$statuses
            .map { _ in () }
            .debounce(for: .milliseconds(300), scheduler: RunLoop.main)
            .sink { _ in MainActor.assumeIsolated { bridge.statusChanged() } }
        if let usage {
            startCompanionUsage(bridge: bridge, usage: usage, settings: settings)
        }
        startCompanionActions(bridge: bridge, projectStore: projectStore, sessionStore: sessionStore, settings: settings)
        sessionStore.companionDelivering = { bridge.isDelivering }
        bridge.log = { AppLog.log(.companion, $0) }
        bridge.writeDiagnostics = { device, text in
            AppLog.log(.companionWatch, "upload from \(device):\n\(text)")
        }
        bridge.onPairRequest = { CompanionPairNotifications.post($0) }
        bridge.onPairRequestResolved = { CompanionPairNotifications.remove($0) }
        if let fixture = LaunchConfig.shared.companionFixture {
            var next = settings.companion
            next.enabled = true
            settings.setCompanion(next)
            bridge.applyFixture(fixture)
        }
        if CompanionBridge.mayRun() {
            companionObservation = settings.$companion
                .map(\.enabled)
                .removeDuplicates()
                .sink { enabled in
                    MainActor.assumeIsolated {
                        if enabled { bridge.start() } else { bridge.stop() }
                    }
                }
        }
        return CompanionSink(
            publish: { bridge.publish($0) },
            redact: { [weak settings] in settings?.companion.redactDetails ?? true },
            describe: { names($0, $1) }
        )
    }

    /// Usage on the watch: `GET /v1/usage` reads the usage store, and every
    /// change to it (or to redaction) is pushed, throttled by the bridge.
    /// `POST /v1/usage/refresh` reads the accounts again — only those the
    /// usage store's own policy lets be read now (`CompanionUsageRefreshPlanner`);
    /// it never clears a credential block or a backoff the way the Mac's own
    /// Refresh button does.
    private func startCompanionUsage(bridge: CompanionBridge, usage: UsageStore, settings: SettingsStore) {
        bridge.refreshUsage = { [weak usage, weak settings] in
            guard let usage, let settings else { return 0 }
            var contexts: [(key: UsageKey, account: UsageAccountContext)] = []
            for provider in AgentProvider.agents where usage.isSupported(provider) && settings.installedProviders.contains(provider) {
                let profiles = settings.accounts(for: provider)
                var accounts = profiles.map {
                    UsageAccountContext(accountID: $0.id, label: $0.displayName,
                                        configDirectory: $0.configDirectory(profilesRoot: settings.profilesRootURL))
                }
                if !profiles.contains(where: { $0.directoryName == nil }) { accounts.insert(.providerDefault, at: 0) }
                contexts += accounts.map { (UsageKey(provider: provider, accountID: $0.accountID), $0) }
            }
            let due = Set(CompanionUsageRefreshPlanner.plan(
                contexts.map { ($0.key, usage.entry(for: $0.key)) }, now: Date()))
            let chosen = contexts.filter { due.contains($0.key) }
            Task { @MainActor [weak usage] in
                for target in chosen {
                    _ = await usage?.refresh(key: target.key, account: target.account, userInitiated: false)
                }
            }
            return chosen.count
        }
        bridge.hiddenUsageAccounts = { [weak settings] in Set(settings?.companion.hiddenUsageAccounts ?? []) }
        bridge.usageReport = { [weak usage, weak settings] redact in
            CompanionUsageMapper.report(
                entries: usage?.entries ?? [:],
                canonical: { key in settings.map { CompanionUsageMapper.canonical(key, accounts: $0.accounts) } ?? key },
                accountName: { key in
                    // Named only when the provider has more than one account:
                    // "Claude · Default" beside nothing else says nothing.
                    guard let settings, settings.accounts(for: key.provider).count > 1 else { return nil }
                    return settings.account(id: key.accountID)?.displayName
                },
                redact: redact,
                now: Date()
            )
        }
        companionUsageObservation = usage.$entries
            .map { _ in () }
            .merge(with: settings.$companion.map(\.redactDetails).removeDuplicates().map { _ in () })
            .debounce(for: .milliseconds(300), scheduler: RunLoop.main)
            .sink { _ in
                MainActor.assumeIsolated { bridge.usageChanged() }
            }
        // Hiding or showing an account on the Mac goes out at once.
        companionUsageFilterObservation = settings.$companion
            .map(\.hiddenUsageAccounts)
            .removeDuplicates()
            .dropFirst()
            .sink { _ in
                // `@Published` fires before the value is stored; read it on
                // the next turn, when the bridge's closure sees it.
                DispatchQueue.main.async {
                    MainActor.assumeIsolated { bridge.usageFilterChanged() }
                }
            }
    }

    /// What a paired device may do beyond reading, each behind its own switch
    /// and the device's own grant (checked by the bridge):
    ///
    /// - answer a permission request a *structured* session asked Uncoil —
    ///   through `respond(toApproval:)`, the call the approval panel uses. A
    ///   terminal session asks in its own interface, which nothing here types
    ///   into, so its requests are listed as "answer on the Mac";
    /// - send a preset reply to a session waiting for input — the prompt
    ///   bar's own input path, one reply per session at a time, with the
    ///   session's state checked again before the text and before Enter
    ///   (`CompanionReplyCoordinator`).
    ///
    /// Every decision goes to the control plane's audit log, with the device.
    private func startCompanionActions(
        bridge: CompanionBridge,
        projectStore: ProjectStore,
        sessionStore: SessionStore,
        settings: SettingsStore
    ) {
        let audit = AuditLog(dataDirectory: ProjectStore.defaultDirectory())
        let registry = TerminalRegistry.shared
        bridge.actionSettings = { [weak settings] in settings?.companion ?? CompanionSettings() }
        bridge.audit = { entry in
            audit.record(
                requestID: UUID().uuidString,
                callerSessionID: nil,
                capability: "companion",
                action: entry.action,
                target: entry.target,
                decision: entry.decision,
                errorCode: entry.errorCode,
                argKeys: entry.argKeys,
                deviceID: entry.deviceID.uuidString,
                detail: entry.detail
            )
        }
        let structuredControl: @MainActor (UUID) -> AgentSessionControl? = { [weak projectStore] id in
            guard registry.isStructured(id),
                  let record = projectStore?.sessions.first(where: { $0.id == id }) else { return nil }
            let control = registry.control(for: id, provider: record.provider)
            return control.capabilities.contains(.approvals) ? control : nil
        }
        bridge.pendingApprovals = { [weak sessionStore] in
            guard let sessionStore else { return [] }
            return sessionStore.codexApprovals.compactMap { id, request in
                guard sessionStore.status(of: id) == .waitingForPermission, structuredControl(id) != nil else { return nil }
                return CompanionPendingApproval(sessionID: id, approvalID: request.id, decisions: request.availableDecisions,
                                                summary: CompanionApprovalSummary.make(title: request.title, detail: request.detail))
            }
        }
        bridge.answerApproval = { [weak sessionStore] approval, decision in
            guard sessionStore?.codexApprovals[approval.sessionID]?.id == approval.approvalID,
                  let control = structuredControl(approval.sessionID) else { return false }
            return control.respond(toApproval: approval.approvalID, decision: decision)
        }
        // Whether a reply may go to a session now — evaluated afresh on every
        // call, which the coordinator makes when the request arrives, again
        // right before the text is typed, and again right before Enter.
        let eligibility: @MainActor (UUID) -> CompanionReplyOutcome = { [weak projectStore, weak sessionStore] id in
            guard let projectStore, let sessionStore,
                  let record = projectStore.sessions.first(where: { $0.id == id }) else { return .unknownSession }
            let structured = registry.isStructured(id)
            // The process must be alive: a dead session's terminal can still
            // be on screen as scrollback. (Agents are launched with `exec`, so
            // the agent *is* the session's process; when it exits there is no
            // shell left behind to type into.)
            let running = !registry.isDead(id)
                && (structured || registry.hasTerminal(for: id) || RuntimeClient.shared.isAlive(sid: id))
            return CompanionReplyEligibility.decide(
                running: running,
                status: sessionStore.status(of: id),
                hasPendingApproval: sessionStore.codexApprovals[id] != nil,
                ready: running && registry.control(for: id, provider: record.provider).isReady,
                permissionSignal: CompanionReplyEligibility.hasReliablePermissionSignal(record.provider, structured: structured),
                inputPrompt: structured || sessionStore.isAtPlainInputPrompt(id)
            )
        }
        let replies = CompanionReplyCoordinator(
            eligibility: eligibility,
            status: { [weak sessionStore] id in sessionStore?.status(of: id) ?? .unknown },
            steps: { [weak projectStore] id, text in
                guard let record = projectStore?.sessions.first(where: { $0.id == id }) else { return nil }
                let provider = record.provider
                if registry.isStructured(id) {
                    // A structured turn: no keystrokes, nothing for a prompt
                    // to misread. The coordinator still re-checks first.
                    return CompanionReplyDelivery.Steps(
                        waitUntilReady: {},
                        typeText: {},
                        settle: {},
                        pressEnter: {
                            Task { @MainActor in
                                await registry.submitText(text, for: id, provider: provider, namesTheSession: false)
                            }
                        }
                    )
                }
                // The terminal path the prompt bar takes (`PTYAgentSessionControl.submit`),
                // split so the state can be checked between its steps. The
                // text is one sanitized line: nothing for bracketed paste.
                let runtime = RuntimeClient.shared
                let parts = RuntimeClient.submissionParts(text, provider: provider)
                return CompanionReplyDelivery.Steps(
                    waitUntilReady: { await runtime.waitUntilInputReady(sid: id, provider: provider) },
                    typeText: { runtime.sendText(parts[0], sid: id) },
                    settle: { try? await Task.sleep(nanoseconds: 300_000_000) },
                    pressEnter: { runtime.sendText(parts[1], sid: id) }
                )
            }
        )
        replies.onAborted = { session, device, stage in
            audit.record(
                requestID: UUID().uuidString,
                callerSessionID: nil,
                capability: "companion",
                action: "session.reply",
                target: session.uuidString,
                decision: "error",
                errorCode: "aborted_state_changed",
                argKeys: [],
                deviceID: device.uuidString,
                detail: "stage=\(stage)"
            )
        }
        companionReplies = replies
        companionReplyObservation = sessionStore.$statuses
            .receive(on: DispatchQueue.main)
            .sink { [weak replies] _ in
                MainActor.assumeIsolated {
                    guard let replies else { return }
                    for id in replies.inFlightSessions { replies.statusChanged(id) }
                }
            }
        bridge.canReply = { [weak replies] id in replies?.canReply(id) ?? false }
        bridge.sendReply = { [weak replies] id, text, device in
            replies?.send(id, text: text, device: device) ?? .unknownSession
        }
    }

    /// Feeds settings what the lifecycle decisions need and settings cannot
    /// see: which providers the session records run, and which migrations the
    /// ledger says were applied. Read-only; nothing migrates here.
    private func startProviderLifecycle(projectStore: ProjectStore, settings: SettingsStore) {
        settings.appliedProviderMigrations = ProviderMigrationLedger
            .load(dataDirectory: ProjectStore.defaultDirectory()).appliedMigrationIDs
        settings.refreshAPIKeyProviders()
        providerLifecycleObservation = projectStore.$sessions
            .map { Set($0.map(\.provider)) }
            .removeDuplicates()
            .sink { [weak settings] providers in settings?.providersInSessions = providers }
    }

    /// Starts the app's services against the stores. Calling it again — from a
    /// second window, or from the same window appearing twice — does nothing.
    func startIfNeeded(
        projectStore: ProjectStore,
        sessionStore: SessionStore,
        settings: SettingsStore,
        usage: UsageStore? = nil
    ) {
        guard !hasStarted else { return }
        hasStarted = true
        self.projectStore = projectStore
        self.sessionStore = sessionStore
        self.settings = settings
        self.usage = usage
        startServices()
    }

    private func startServices() {
        // Bound once, non-optionally, so the closures below capture the stores
        // rather than an optional that has to be unwrapped at every use.
        guard let projectStore, let sessionStore, let settings else { return }
        startEconomics(projectStore: projectStore, sessionStore: sessionStore)
        if sessionStore.hookServer == nil {
            let projects = projectStore
            let sessions = sessionStore
            sessionStore.startHookServer(
                projectResolver: { path in projects.project(containing: path) },
                sessionResolver: { project, event in
                    sessions.sessionID(
                        forProviderSessionID: event.sessionID,
                        cwd: event.cwd,
                        projectSessions: projects.sessions(for: project.id),
                        project: project,
                        eventProvider: event.provider
                    )
                },
                touchSession: { id in
                    projects.noteActivity(id)
                },
                notificationPrefs: { [weak settings] in
                    settings?.notifications ?? NotificationPrefs()
                },
                sessionTitle: { id in
                    projects.sessions.first(where: { $0.id == id })?.displayTitle
                },
                applyMeta: { id, providerSessionID, titleCandidate in
                    projects.updateSession(id) { record in
                        if let providerSessionID {
                            record.providerSessionID = providerSessionID
                        }
                        if let titleCandidate, record.hasPlaceholderTitle {
                            record.title = titleCandidate
                        }
                    }
                },
                endSession: { id in
                    projects.markSessionEnded(id, exitCode: nil)
                }
            )
            startNotificationBridges()
        }
        // The daemon reports what it still has at every handshake; that is the
        // moment the sidebar can tell a session that survived the app from one
        // that did not.
        RuntimeClient.shared.onAliveSessions = { [weak sessionStore, weak projectStore] alive in
            guard let sessionStore, let projectStore else { return }
            // Before reconciling: a session that was asleep when the app quit
            // must get its status back, or it reopens looking terminated.
            SessionSleepService.restoreStatuses(
                projectStore: projectStore, sessionStore: sessionStore
            )
            let unaccountedFor = sessionStore.reconcile(
                aliveSessionIDs: alive,
                records: projectStore.sessions,
                markEnded: { projectStore.markSessionEnded($0, exitCode: nil) }
            )
            // Sessions the daemon left out of this answer are shown as not yet
            // known, and asked about once more. Only the second silence counts
            // as a death — a daemon that answered mid-restart gets to correct
            // itself before the app closes a running agent on disk.
            guard !unaccountedFor.isEmpty else { return }
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                RuntimeClient.shared.requestSessionList()
            }
        }
        RunRegistry.shared.connectSupervisor()
        startProviderLifecycle(projectStore: projectStore, settings: settings)
        startAttention(projectStore: projectStore, sessionStore: sessionStore, settings: settings)
        startControlPlane()
        // Drop directories whose sessions are gone. Once at start rather than
        // on a timer: the only thing that creates them is a session that no
        // longer exists, and that set does not change while the app runs.
        projectStore.pruneDroppedImages()
        Task {
            await settings.resolveBinaries()
            // Asked once at start so the badge on the settings button means
            // something before anyone opens Settings. It used to be asked only
            // by the Agents screen's own `.task`, which is to say only by
            // people who already suspected there was an update.
            await settings.checkCLIUpdates()
        }
    }

    /// Starts recording activity for Economics. Off under UI testing, where
    /// fixture sessions would write time nobody worked.
    private func startEconomics(projectStore: ProjectStore, sessionStore: SessionStore) {
        guard !LaunchConfig.shared.isUITesting, ActivityRecorder.shared == nil else { return }
        let info = Bundle.main.infoDictionary
        let version = "\(info?["CFBundleShortVersionString"] as? String ?? "?") (\(info?["CFBundleVersion"] as? String ?? "?"))"
        let database: EconomicsDatabase
        do {
            database = try EconomicsDatabase(
                dataDirectory: ProjectStore.defaultDirectory(),
                deviceID: EconomicsDevice.id(),
                appVersion: version
            )
        } catch {
            AppLog.log(.app, "economics: database unavailable: \(error)")
            return
        }
        let recorder = ActivityRecorder(
            database: database,
            sessionInfo: { [weak projectStore, weak sessionStore] id in
                guard let record = projectStore?.sessions.first(where: { $0.id == id }) else { return nil }
                return ActivitySessionInfo(
                    projectID: record.projectID,
                    provider: record.provider,
                    modelID: sessionStore?.reportedModel[id],
                    accountID: record.accountID
                )
            },
            currentStatus: { [weak sessionStore] id in sessionStore?.status(of: id) ?? .unknown },
            liveSessions: { [weak projectStore] in projectStore?.sessions.map(\.id) ?? [] }
        )
        recorder.onError = { AppLog.log(.app, "economics: \($0)") }
        ActivityRecorder.shared = recorder
        recorder.start()
        economicsLifecycle = EconomicsLifecycle(recorder: recorder)

        // History from the agents' own transcripts: what ran before recording
        // began, in other terminals, and every response's tokens.
        let dataDirectory = ProjectStore.defaultDirectory()
        let importer = TranscriptImporter(
            databaseURL: database.url,
            deviceID: EconomicsDevice.id(),
            appVersion: version,
            sources: {
                TranscriptImporter.defaultSources(
                    profilesRoot: dataDirectory.appendingPathComponent("profiles", isDirectory: true)
                )
            }
        )
        importer.onError = { AppLog.log(.app, "economics import: \($0)") }
        EconomicsImportStatus.shared.attach(importer)
        // After launch has settled: the first pass reads months of history.
        DispatchQueue.main.asyncAfter(deadline: .now() + 15) {
            EconomicsImportStatus.shared.refresh()
        }
    }

    /// Wires the two notification sources that are not the hook reducer:
    /// attention rows (failing tests, lost logins, finished tasks) and the
    /// repeat-reminder sweep for states nobody has answered.
    private func startNotificationBridges() {
        // Bound once, non-optionally, so the closures below capture the stores
        // rather than an optional that has to be unwrapped at every use.
        guard let projectStore, let sessionStore, let settings else { return }
        let projects = projectStore
        let sessions = sessionStore
        let store = settings

        AttentionStore.shared.onNewItems = { [weak store] items in
            guard let prefs = store?.notifications else { return }
            for item in items {
                guard let event = item.kind.notificationEvent,
                      let projectID = item.projectID,
                      let sessionID = item.sessionID
                else { continue }
                sessions.notify(
                    event,
                    title: projects.projects.first { $0.id == projectID }?.name ?? "Uncoil",
                    body: String(localized: "\(item.kind.label) · \(item.title)"),
                    projectID: projectID,
                    sessionID: sessionID,
                    prefs: prefs
                )
            }
        }

        // Agents an Uncoil Auto conversation is directing report through that
        // conversation; how much they still notify on their own is its
        // setting. A session in no conversation is never touched here.
        sessionStore.directedNotificationFilter = { [weak store] sessionID, event in
            guard let store else { return false }
            let visible: UUID? = if case .session(let id) = Router.shared.currentSelection { id } else { nil }
            return DirectedAgentNotifications.mutes(
                event,
                mode: store.uncoilAuto.notifications,
                directors: UncoilAutoConversationState.conversations(directing: sessionID),
                visibleSessionID: visible,
                appIsActive: NSApp?.isActive ?? false)
        }
        sessionStore.startNotificationReminders(
            prefs: { [weak store] in store?.notifications ?? NotificationPrefs() },
            projectID: { id in projects.sessions.first { $0.id == id }?.projectID },
            projectName: { id in
                guard let projectID = projects.sessions.first(where: { $0.id == id })?.projectID
                else { return nil }
                return projects.projects.first { $0.id == projectID }?.name
            },
            sessionTitle: { id in projects.sessions.first { $0.id == id }?.displayTitle },
            // The sidebar's "seen" and the banner filter answer from one
            // source: the sessions on screen (`visibleSessionIDs`), which the
            // sweep reads itself; the selection stays as the main window's.
            visibleSessionID: {
                if case .session(let id) = Router.shared.currentSelection { return id }
                return nil
            }
        )
    }

    /// Starts the MCP control-plane socket server. Gated off under UI testing
    /// unless -control-plane is passed (mirrors the runtime daemon gating).
    private func startControlPlane() {
        // Bound once, non-optionally, so the closures below capture the stores
        // rather than an optional that has to be unwrapped at every use.
        guard let projectStore, let sessionStore, let settings else { return }
        guard sessionStore.controlServer == nil else { return }
        let gatedOn = !LaunchConfig.shared.isUITesting
            || ProcessInfo.processInfo.arguments.contains("-control-plane")
        guard gatedOn else { return }

        let dataDir = ProjectStore.defaultDirectory()
        let version = (Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String) ?? "0.1.0"
        let router = CapabilityRouter(
            projectStore: projectStore,
            sessionStore: sessionStore,
            settings: settings,
            audit: AuditLog(dataDirectory: dataDir),
            dataDirectory: dataDir,
            appVersion: version
        )
        router.hookServerRunning = { [weak sessionStore] in sessionStore?.hookServer != nil }
        // What a session created through the control plane may ask for is
        // what the new-session sheet offers: the installed CLIs and the
        // options each one documents.
        router.providerInstalled = { [weak settings] provider in
            if settings?.binaryPath(for: provider) != nil { return true }
            guard let name = provider.descriptor.cliBinaryName else { return false }
            return AgentAdapterSupport.locateBinary(name) != nil
        }
        router.launchCapabilities = { [weak settings] provider in
            await AgentLaunchCatalog.detect(
                provider: provider, binaryPath: settings?.binaryPath(for: provider))
        }

        // Directional permission service, shared with the Settings → İzinler pane.
        let permissions = PermissionService(dataDirectory: dataDir)
        permissions.pendingTTL = settings.permissionTimeout
        sessionStore.permissionService = permissions
        router.permissions = permissions
        permissionWindow = PermissionApprovalWindow(permissions: permissions, projects: projectStore)

        // Permission banners: tapping opens the session; only non-sensitive
        // grants can be answered from the notification itself.
        let notifications = PermissionNotificationCenter.shared
        notifications.permissions = permissions
        notifications.notificationPrefs = { [weak settings] in
            settings?.notifications ?? NotificationPrefs()
        }
        notifications.sessionResolver = { [weak projectStore] raw in
            guard let id = UUID(uuidString: raw) else { return nil }
            return projectStore?.sessions.first { $0.id == id }
        }
        notifications.activate()
        permissions.onRequestCreated = { [weak self, weak projectStore] request in
            self?.permissionWindow?.refresh()
            let target = request.targetSessionID ?? request.fromSessionID
            let projectID = UUID(uuidString: target).flatMap { id in
                projectStore?.sessions.first { $0.id == id }?.projectID
            }
            notifications.post(request, projectID: projectID)
        }

        permissionWindow?.refresh()
        if LaunchConfig.shared.isUITesting,
           ProcessInfo.processInfo.arguments.contains("-permission-fixture"),
           let caller = projectStore.sessions.first {
            if ProcessInfo.processInfo.arguments.contains("-permission-long-fixture"),
               let target = projectStore.sessions.dropFirst().first {
                projectStore.updateSession(caller.id) {
                    $0.title = String(repeating: "A long session title ", count: 12)
                }
                permissions.request(grantKey: "sessions.approve", from: caller.id.uuidString,
                                    target: target.id.uuidString)
            } else {
                permissions.request(grantKey: "computer.inspect", from: caller.id.uuidString, target: nil)
            }
        }

        // Child-session launcher: spawn the PTY through the normal terminal
        // path so the child shows up in the sidebar like any session, then
        // deliver its initial prompt once the agent is ready.
        router.childLauncher = { [weak projectStore, weak settings, weak sessionStore] record, prompt in
            guard let projectStore, let settings, let sessionStore,
                  let project = projectStore.projects.first(where: { $0.id == record.projectID })
            else { return }
            SessionPromptDelivery.deliver(
                prompt ?? "", to: record, project: project,
                settings: settings, sessionStore: sessionStore,
                projectStore: projectStore)
        }

        let server = ControlPlaneServer(
            socketPath: ControlPlaneServer.defaultSocketPath(), router: router)
        do {
            try server.start()
            sessionStore.controlServer = server
            McpStatusStore.shared.setServing(true)
        } catch {
            McpStatusStore.shared.setServing(false)
            NSLog("Uncoil control plane could not start: \(error)")
        }
        startExtensionSecretServer()
    }

    /// Serves MCP secrets to `uncoil-extension`. Secret values live in the
    /// Keychain and are handed over per launch, so they never reach a config
    /// file, a manifest or a log.
    private func startExtensionSecretServer() {
        guard let sessionStore else { return }
        guard sessionStore.extensionSecretServer == nil else { return }
        let launcher = ExtensionLauncherService(
            layout: .default(),
            launcherPath: ExtensionLauncherService.bundledLauncherPath()
        )
        let store = ExtensionSecretStore()
        let server = ExtensionSecretServer(
            socketPath: ExtensionSecretServer.defaultSocketPath()
        ) { extensionID in
            guard let entry = launcher.readManifest()?.entry(id: extensionID) else {
                return .failure("bilinmeyen extension: \(extensionID)")
            }
            guard !entry.isQuarantined else {
                return .failure("\(extensionID) karantinada")
            }
            let resolved = store.environment(for: extensionID, keys: entry.secretKeys)
            guard resolved.missing.isEmpty else {
                return .failure(
                    "eksik secret: \(resolved.missing.joined(separator: ", "))"
                )
            }
            return .success(resolved.environment)
        }
        do {
            try server.start()
            sessionStore.extensionSecretServer = server
        } catch {
            NSLog("Uncoil extension secret server could not start: \(error)")
        }
    }
}
