import SwiftUI

/// Settings, built on the platform's own furniture — a source list of
/// categories, `Form(.grouped)` detail pages, system controls and system type —
/// wearing Uncoil's palette.
///
/// The structure is AppKit's because that is what a user arrives expecting from
/// every other app they own; the colours are ours because a settings window that
/// looks like a different application than the one it configures is jarring. So
/// the layout, spacing and control behaviour are stock, and the surfaces,
/// accent, text and status colours come from `ThemeStore`.
struct SettingsView: View {
    @EnvironmentObject private var settings: SettingsStore
    @EnvironmentObject private var sessionStore: SessionStore
    @EnvironmentObject private var theme: ThemeStore

    @State private var pane: Pane = .general
    @State private var search = ""
    @State private var columnVisibility = NavigationSplitViewVisibility.all

    // MARK: - Structure

    /// The six things settings are actually about, plus About.
    ///
    /// There were eight, and four of them held a single page — a category of
    /// one is a heading pretending to be a group, and it pushed the pages that
    /// really belonged together apart. Pages also sat where they had been
    /// written rather than where they are looked for: Quick Launch is a strip
    /// in the interface and was filed under Agents, and Status Tracking writes
    /// into Claude's own `settings.json`, which makes it an integration with a
    /// CLI rather than a privacy setting.
    ///
    /// Raw values are not load-bearing here — deep links address *panes* — so
    /// a category can be renamed without breaking anything.
    enum Category: String, CaseIterable, Identifiable {
        case general
        case agents
        case integrations
        case appearance
        case advanced
        case about

        var id: String { rawValue }

        var title: String {
            switch self {
            case .general: String(localized: "General")
            case .agents: String(localized: "Agents")
            case .integrations: String(localized: "Integrations")
            case .appearance: String(localized: "Appearance")
            case .advanced: String(localized: "Advanced")
            case .about: String(localized: "About")
            }
        }

    }

    /// One detail page.
    ///
    /// Not `CaseIterable`: the Agents category has one page per agent, so the
    /// list is partly derived from what is installed on this Mac. `id` is the
    /// stable address — the command palette, deep links and the UI tests use
    /// it — and an agent page's is `agent.<provider>`.
    enum Pane: Hashable, Identifiable {
        case general
        case input

        /// Which agent CLIs exist and how deeply each is connected. The pages
        /// below configure one agent; this one is about the set of them, and it
        /// is also the only place to reach an agent that is not installed.
        case agents
        /// Everything about one agent: its logins, what it does on its own,
        /// and the CLI Uncoil runs.
        case agent(AgentProvider)
        case blueprints

        case notifications

        case theme
        /// How a session that wants you is marked, and where that shows.
        case attention
        /// Named sets of interface settings — not the session presets.
        case interfacePresets
        case menuBar
        case launcher
        /// The pinned pages and search field at the top of the sidebar.
        case sidebarPages

        case permissions
        case mcp
        case drivers
        case github
        case sshHosts
        /// The Watch & iPhone companion bridge.
        case companion
        case privacyData

        case about

        var id: String {
            switch self {
            case .general: "general"
            case .input: "input"
            case .agents: "agents"
            case .agent(let provider): "agent.\(provider.rawValue)"
            case .blueprints: "blueprints"
            case .notifications: "notifications"
            case .theme: "theme"
            case .attention: "attention"
            case .interfacePresets: "interfacePresets"
            case .menuBar: "menuBar"
            case .launcher: "launcher"
            case .sidebarPages: "sidebarPages"
            case .permissions: "permissions"
            case .mcp: "mcp"
            case .drivers: "drivers"
            case .github: "github"
            case .sshHosts: "sshHosts"
            case .companion: "companion"
            case .privacyData: "privacyData"
            case .about: "about"
            }
        }

        /// Everything that does not depend on what is installed. Reading order
        /// within a category is the order here.
        static let fixed: [Pane] = [
            .general, .input, .notifications,
            .agents, .blueprints,
            .theme, .attention, .interfacePresets, .menuBar, .launcher, .sidebarPages,
            .github, .sshHosts, .drivers, .companion,
            .permissions, .mcp, .privacyData,
            .about,
        ]

        /// The source list. Agent pages are deliberately absent: one row per
        /// agent would grow the sidebar with every CLI installed and restate
        /// the list the Agents page already shows. They are reached by opening
        /// a row there, and the sidebar keeps Agents selected while one is open.
        static var sidebar: [Pane] { fixed }

        /// What the command palette and the search box may offer — the source
        /// list plus every agent's page, installed or not: a user looking for
        /// Codex should find its page and read that it is missing, rather than
        /// find nothing and conclude Uncoil has no such setting.
        static let searchable: [Pane] = fixed + AgentProvider.agents.map(Pane.agent) + [.agent(.uncoil)]

        /// Which row in the source list is the home of this page. An agent page
        /// has no row of its own, so it keeps its parent lit.
        var sidebarPane: Pane {
            if case .agent = self { return .agents }
            return self
        }

        var category: Category {
            switch self {
            // When Uncoil may interrupt you is an app-wide preference, and it
            // is one page now, so it sits beside the others rather than under
            // a heading of its own.
            case .general, .input, .notifications: .general
            case .agents, .agent, .blueprints: .agents
            // How Uncoil looks and what it puts in front of you.
            case .theme, .attention, .interfacePresets, .menuBar, .launcher, .sidebarPages: .appearance
            // What Uncoil connects to, separately from what Uncoil is. A
            // GitHub token and a Computer Use driver are things a user brings
            // and can take away again; the control plane and the retention
            // policy are the app itself.
            case .github, .sshHosts, .drivers, .companion: .integrations
            // The machinery: what agents are allowed to do, how Uncoil talks to
            // them, and what it keeps. Rarely visited, and nothing here is
            // needed to get work done.
            case .permissions, .mcp, .privacyData: .advanced
            case .about: .about
            }
        }

        var title: String {
            switch self {
            case .general: String(localized: "General")
            case .input: String(localized: "Keyboard and Input")
            case .agents: String(localized: "Installed Agents")
            case .agent(let provider): provider.descriptor.displayName
            case .blueprints: String(localized: "Blueprints")
            case .launcher: String(localized: "Quick Launch")
            case .sidebarPages: String(localized: "Sidebar")
            case .notifications: String(localized: "Notifications")
            case .menuBar: String(localized: "Menu Bar")
            case .theme: String(localized: "Theme and Colours")
            case .attention: String(localized: "Attention")
            case .interfacePresets: String(localized: "Interface Presets")
            case .permissions: String(localized: "Permissions")
            case .privacyData: String(localized: "Data and Transcripts")
            case .github: "GitHub"
            case .sshHosts: String(localized: "SSH Hosts")
            case .companion: String(localized: "Watch & iPhone")
            case .drivers: String(localized: "Drivers")
            case .mcp: String(localized: "Uncoil MCP")
            case .about: String(localized: "About")
            }
        }

        var symbolName: String {
            switch self {
            case .general: "gearshape"
            case .input: "keyboard"
            case .agents: "point.3.connected.trianglepath.dotted"
            case .agent: "person.2"
            case .blueprints: "square.grid.2x2"
            case .launcher: "bolt"
            case .sidebarPages: "sidebar.left"
            case .notifications: "bell"
            case .menuBar: "menubar.rectangle"
            case .theme: "paintpalette"
            case .attention: "light.beacon.max"
            case .interfacePresets: "square.stack.3d.up"
            case .permissions: "lock.shield"
            case .privacyData: "externaldrive.badge.person.crop"
            case .github: "chevron.left.forwardslash.chevron.right"
            case .sshHosts: "server.rack"
            case .companion: "applewatch"
            case .drivers: "puzzlepiece.extension"
            case .mcp: "point.3.connected.trianglepath.dotted"
            case .about: "info.circle"
            }
        }

        /// Search terms (Turkish + English) matched by the filter box. They name
        /// the *settings inside* the page, not the page — searching "sessiz"
        /// should find the sound picker even though no page is called that.
        var keywords: String {
            switch self {
            case .general:
                "varsayılan default editör editor agent dil language kapanış quit çıkış kısayol hotkey komut paleti palette kenar çubuğu sidebar oturum session liste list daha fazla load more sayfa page göster show"
            case .input: "klavye keyboard shift enter newline satır line yapıştır paste görsel image ⌘v pano clipboard giriş input option meta alt değiştirici modifier"
            case .agents: "agent ajan bağla connect hook kanca algıla detect tara scan kurulu installed seviye level konum location bul locate yol path kurulum install bulunamadı not found"
            // An agent page holds what four matrices used to, so it answers to
            // all of their terms — plus the agent's own name, which is what a
            // user actually types.
            case .agent(.uncoil):
                "uncoil auto bildirim notification sessiz mute hedef target orkestra orchestrate effort çaba seviye level öneri suggest advisor danışman model laya mlx system 1 erişim access izin allow ajan agent karar decision log kayıt fine-tune"
            case .agent(let provider):
                "\(provider.descriptor.displayName) \(provider.descriptor.fullName) hesap account login giriş profil profile e-posta email cli güncelle update sürüm version brew npm kurulum install parametre argüman argument model flag bayrak davranış behavior mod mode auto plan onay approval yetki varsayılan default konum location yol path"
            case .blueprints: "blueprint şema plan iskelet scaffold kurulum setup yeni proje new project prompt şablon template klasör yapısı structure"
            case .sidebarPages: "kenar çubuğu sidebar sabit pinned sayfa page kutucuk tile grid ızgara arama search alan field ekonomi economics eklenti extensions sırala reorder sürükle drag"
            case .launcher: "kısayol shortcut hızlı quick launch başlat strip şerit sırala reorder sürükle drag terminal agent"
            // One page, so it answers to everything the four used to.
            case .notifications: "bildirim notification izin permission ses sound gruplama grouping teslimat delivery arka plan background olay event girdi input tur tamamlandı turn hata error sorun görev task merge öncelik priority hatırlatma reminder tekrar repeat aralık interval ikinci kez bekliyor waiting sessiz saat quiet hours rahatsız etme do not disturb gece night odak focus"
            case .menuBar: "menü bar menubar ikon icon simge sayaç counter status durum çubuğu mark"
            case .theme: "tema theme renk color açık koyu light dark terminal palet palette"
            case .attention: "dikkat attention yanıp sönme blink blinking nabız pulse animasyon animation hareket motion gösterge indicator çerçeve border kenarlık dolgu wash parıltı glow nokta dot çubuk bar renk color yoğunluk intensity hız speed eğri curve görüldü seen viewed okundu read izin permission yalnızca only rozet badge dock zıplama bounce afiş banner ses sound menü bar sayaç count azalt reduce motion erişilebilirlik accessibility kontrast contrast uncoil auto kenar çubuğu sidebar vurgu highlight"
            case .interfacePresets: "hazır ayar preset ön ayar profil profile sessiz quiet sakin calm yüksek loud yalnızca izin permission only hareket motion azalt reduced içe aktar import dışa aktar export kaydet save geri al undo yedek backup tema theme görünüm look paylaş share"
            case .permissions: "izin permission mcp grant onay approval agent kontrol control computer use browser"
            case .privacyData: "transcript kayıt saklama retention veri data gizlilik privacy sil temizle delete clear"
            case .github: "github token pr pull request giriş login sign in"
            case .sshHosts: "ssh host sunucu server uzak remote makine machine bağlantı connection config include terminal alias proje project"
            case .companion: "saat watch apple watch iphone telefon phone eşleştir pair kod code bildirim notification yerel ağ local network bonjour köprü bridge companion"
            case .drivers: "sürücü driver agent-browser cua computer use kurulum install"
            case .mcp: "mcp control plane kontrol düzlemi araç tool uncoil_projects sunucu server soket socket kurulum install yapılandırma configure"
            case .about: "hakkında about sürüm version update updates güncelleme kanal channel stable edge veri klasörü data folder debug bundle kaldır uninstall"
            }
        }

        var searchText: String { "\(title) \(category.title) \(keywords)".lowercased() }

        /// Deep links written before the pane tree was reorganised.
        ///
        /// The four cross-agent matrices — accounts, CLI tools, run parameters,
        /// working mode — no longer exist as pages. A link to one cannot name
        /// which agent was meant, so it lands on the Agents page, which lists
        /// them all and is one click from every setting the matrix held.
        static func resolve(_ raw: String) -> Pane? {
            if let match = searchable.first(where: { $0.id == raw }) { return match }
            switch raw {
            case "installedAgents": return .agents
            // The preset editor is gone; presets are roles in code now, and
            // the page that comes closest to what the editor was for — which
            // agent does what — is the agents list.
            case "presets": return .agents
            // Installing an agent's status hooks is what the Agents list does
            // with Connect; the page that did it a second time is gone.
            case "hooks": return .agents
            case "accounts", "cliTools", "launchArgs", "agentBehavior": return .agents
            // A project's own notification settings moved beside the
            // project, into its settings sheet; the deep link lands on the
            // notification defaults they inherit from.
            // Notifications were four pages: General, Events, Reminders,
            // Quiet Hours. They are one.
            case "notificationEvents", "reminders", "quietHours": return .notifications
            case "projectNotifications": return .notifications
            case "defaults": return .general
            case "notificationSounds": return .notifications
            case "transcripts": return .privacyData
            // The pulse controls lived on the theme page before they had one
            // of their own.
            case "attentionEmphasis", "sidebarPulse": return .attention
            // The keyboard and paste settings moved off the agent page.
            case "keyboard", "shiftEnter", "imagePaste", "optionAsMeta": return .input
            default: return nil
            }
        }
    }

    private func panes(in category: Category) -> [Pane] {
        Pane.sidebar.filter { $0.category == category }
    }

    /// The sidebar selects the page's home row, not the page: an agent detail
    /// page keeps Agents lit rather than clearing the selection, which would
    /// leave the window looking as though nothing were open.
    private var sidebarSelection: Binding<Pane?> {
        Binding(get: { pane.sidebarPane }, set: { if let new = $0 { pane = new } })
    }

    private var matches: [Pane] {
        let query = search.trimmingCharacters(in: .whitespaces).lowercased()
        guard !query.isEmpty else { return [] }
        return Pane.searchable.filter { $0.searchText.contains(query) }
    }

    private var isSearching: Bool { !matches.isEmpty || !search.trimmingCharacters(in: .whitespaces).isEmpty }

    /// See the `.id` on the detail pane for why this exists and why the Theme
    /// pane is the exception.
    private var paletteIdentity: AnyHashable {
        pane == .theme ? AnyHashable(theme.palette.isLight) : AnyHashable(theme.palette)
    }

    // MARK: - Body

    var body: some View {
        NavigationSplitView(columnVisibility: $columnVisibility) {
            sidebar
                .navigationSplitViewColumnWidth(min: 186, ideal: 208, max: 260)
        } detail: {
            detail
                // Scoped to the detail pane rather than to the whole split
                // view. `.id` rebuilds what it is attached to, and attached to
                // the window it rebuilt the sidebar as well — which threw the
                // source list back to the top every time the theme changed,
                // right when the user was in Theme and Colours looking at it.
                // The sidebar does not need it: it is drawn by this view's own
                // body, which re-evaluates when `theme` publishes.
                .id(paletteIdentity)
        }
        .navigationTitle(pane.title)
        .navigationSubtitle(pane.category.title)
        .searchable(text: $search, placement: .sidebar, prompt: String(localized: "Search settings"))
        .frame(minWidth: 700, idealWidth: 840, minHeight: 460, idealHeight: 620)
        .tint(Theme.highlight)
        .foregroundStyle(Theme.text)
        .background(Theme.bg)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("settings.container")
        .onAppear { applyRequestedPane() }
        .onReceive(Router.shared.$requestedPane) { _ in applyRequestedPane() }
    }

    @ViewBuilder
    private var sidebar: some View {
        List(selection: sidebarSelection) {
            if isSearching {
                Section("Results") {
                    if matches.isEmpty {
                        Text("No matching setting")
                            .foregroundStyle(Theme.textFaint)
                    }
                    ForEach(matches) { paneRow($0, showsCategory: true) }
                }
            } else {
                ForEach(Category.allCases) { category in
                    Section(category.title) {
                        ForEach(panes(in: category)) { paneRow($0, showsCategory: false) }
                    }
                }
            }
        }
        .uncoilScrollers()
        .listStyle(.sidebar)
        .scrollContentBackground(.hidden)
        .background(Theme.panel)
    }

    private func paneRow(_ candidate: Pane, showsCategory: Bool) -> some View {
        NavigationLink(value: candidate) {
            Label {
                HStack(spacing: 6) {
                    VStack(alignment: .leading, spacing: 1) {
                        Text(candidate.title)
                        if showsCategory {
                            Text(candidate.category.title)
                                .font(.caption2)
                                .foregroundStyle(Theme.textFaint)
                        }
                    }
                    Spacer(minLength: 0)
                    // Red, like the gear's: the same alert, one step closer.
                    CountBadge(count: attentionCount(for: candidate), surround: Theme.panel)
                        .accessibilityIdentifier("settings.pane.\(candidate.id).badge")
                }
            } icon: {
                Image(systemName: candidate.symbolName)
                    .foregroundStyle(pane == candidate ? Theme.highlight : Theme.textDim)
            }
        }
        .tag(candidate)
        .accessibilityIdentifier("settings.pane.\(candidate.id)")
    }

    @ViewBuilder
    private var detail: some View {
        switch pane {
        case .general: GeneralSettingsPage()
        case .input: InputSettingsPage()
        case .agents: AgentsSettingsPage(open: { pane = .agent($0) })
        case .agent(.uncoil):
            UncoilAutoSettingsPage(back: { pane = .agents })
        case .agent(let provider):
            AgentSettingsPage(provider: provider, back: { pane = .agents })
        case .blueprints: BlueprintsSettingsPage()
        case .launcher: LauncherSettingsPage()
        case .sidebarPages: SidebarSettingsPage()
        case .notifications: NotificationsSettingsPage()
        case .menuBar: MenuBarSettingsPage()
        case .theme: AppearanceSettingsPage()
        case .attention: AttentionSettingsPage()
        case .interfacePresets: InterfacePresetsSettingsPage()
        case .permissions:
            if let service = sessionStore.permissionService {
                PermissionsSettingsPage(service: service)
            } else {
                SettingsUnavailablePage(
                    symbol: "lock.slash",
                    title: String(localized: "Control plane not running"),
                    detail: String(localized: "No permission request arrives while the MCP control plane is off.")
                )
            }
        case .privacyData: PrivacyDataSettingsPage()
        case .github: GitHubSettingsPage()
        case .sshHosts: SSHHostsSettingsPage()
        case .companion: CompanionSettingsPage()
        case .drivers: DriversSettingsPage()
        case .mcp: McpSettingsPage()
        case .about: AboutSettingsPage()
        }
    }

    /// The same count the sidebar's gear carries, on the row that leads to it,
    /// so the trail from the badge to its source never goes cold.
    private func attentionCount(for candidate: Pane) -> Int {
        switch candidate {
        case .agents: settings.pendingCLIUpdates.count + settings.pendingProviderMigrations.count
        case .agent(let provider):
            (settings.updateAvailable(for: provider) ? 1 : 0)
                + (settings.pendingProviderMigrations.contains(provider) ? 1 : 0)
        default: 0
        }
    }

    private func applyRequestedPane() {
        guard let raw = Router.shared.requestedPane,
              let requested = Pane.resolve(raw) else { return }
        pane = requested
        search = ""
        _ = Router.shared.takePane()
    }
}

/// Stand-in for a page whose backing service is not running.
struct SettingsUnavailablePage: View {
    let symbol: String
    let title: String
    let detail: String

    var body: some View {
        ContentUnavailableView {
            Label(title, systemImage: symbol)
        } description: {
            Text(detail)
        }
    }
}
