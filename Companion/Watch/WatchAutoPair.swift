import SwiftUI
import WatchKit

/// Find Mac and the approval that follows it, on the watch.
///
/// The watch reads its own address and netmask (`getifaddrs`), asks every
/// neighbour on its subnet whether Uncoil is listening (`GET /v1/hello`, the
/// shared `CompanionScanner`), and lists the Macs as they answer. Picking one
/// sends a pairing request; the Mac shows it with the same four-digit code the
/// watch shows, and once it is allowed there the watch collects its token.
@MainActor
final class WatchAutoPairModel: ObservableObject {
    enum ScanState: Equatable {
        case idle
        case scanning(CompanionScanProgress)
        case finished(seconds: Double)
        /// No address of its own and nothing remembered: nothing to scan.
        case noNetwork
    }

    enum ApprovalState: Equatable {
        case idle
        case asking
        case waiting(code: String)
        case approved
        case denied
        case expired
        case failed(String)
    }

    @Published private(set) var scanState: ScanState = .idle
    @Published private(set) var found: [CompanionFoundMac] = []
    /// What is being scanned, e.g. `192.168.1.0/24`, for the progress line.
    @Published private(set) var scanLabel: String?
    @Published private(set) var approval: ApprovalState = .idle

    private let model: WatchModel
    private var scanTask: Task<Void, Never>?
    private var approvalTask: Task<Void, Never>?
    private let scanSession = CompanionScanner.makeSession()
    private let session = CompanionBridgeClient.makeSession()

    init(model: WatchModel) {
        self.model = model
    }

    var isScanning: Bool {
        if case .scanning = scanState { return true }
        return false
    }

    // MARK: Scan

    func startScan() {
        scanTask?.cancel()
        found = []
        let interfaces = CompanionInterfaces.ipv4()
        var plan = CompanionScanPlan.forInterfaces(interfaces, hints: model.scanHints)
        if interfaces.isEmpty {
            // No address of our own: fall back to the subnet of the last
            // address that worked, if there is one.
            let around = model.scanHints.compactMap(CompanionIPv4.init).first
            if let around, let mask = CompanionIPv4("255.255.255.0") {
                plan = CompanionScanPlan(hosts: model.scanHints + CompanionScanPlan.hosts(around: around, netmask: mask))
            }
        }
        guard !plan.hosts.isEmpty else {
            scanLabel = nil
            scanState = .noNetwork
            return
        }
        if let first = interfaces.first, let prefix = first.netmask.prefixLength {
            let width = max(prefix, CompanionScanPlan.narrowestPrefix)
            let network = CompanionIPv4(first.address.value & (width == 0 ? 0 : ~(UInt32.max >> UInt32(width))))
            scanLabel = "\(network)/\(width)"
        } else {
            scanLabel = nil
        }
        let scanner = CompanionScanner.live(plan: plan, session: scanSession)
        scanner.onFound = { [weak self] mac in
            guard let self else { return }
            // A Mac that can be allowed with a click goes above an older one.
            let index = mac.supportsApproval ? (self.found.firstIndex { !$0.supportsApproval } ?? self.found.count) : self.found.count
            self.found.insert(mac, at: index)
            WKInterfaceDevice.current().play(.click)
        }
        scanner.onProgress = { [weak self] progress in self?.scanState = .scanning(progress) }
        let started = Date()
        scanState = .scanning(CompanionScanProgress(done: 0, total: plan.hosts.count, phase: 1))
        scanTask = Task { [weak self] in
            _ = await scanner.run()
            guard let self, !Task.isCancelled else { return }
            self.scanState = .finished(seconds: Date().timeIntervalSince(started))
            #if DEBUG
            WatchAutomation.scanFinished(self)
            #endif
        }
    }

    func cancelScan() {
        scanTask?.cancel()
        scanTask = nil
        if isScanning { scanState = .idle }
    }

    // MARK: Approval

    func requestApproval(_ mac: CompanionFoundMac) {
        approvalTask?.cancel()
        let flow = CompanionApprovalFlow(host: mac.host, port: mac.port, deviceName: WKInterfaceDevice.current().name)
        approval = .asking
        approvalTask = Task { [weak self] in
            do {
                let answer = try await flow.run(session: self?.session ?? .shared) { pending in
                    await MainActor.run {
                        self?.approval = .waiting(code: pending.confirmationCode ?? flow.confirmationCode)
                        WKInterfaceDevice.current().play(.notification)
                    }
                }
                guard let self, !Task.isCancelled else { return }
                switch answer.state {
                case .approved:
                    guard let pairing = answer.pairing else {
                        self.approval = .failed(String(localized: "The Mac allowed the watch but sent no token. Try again."))
                        return
                    }
                    self.approval = .approved
                    WKInterfaceDevice.current().play(.success)
                    self.model.adoptApproval(pairing, host: mac.host, port: mac.port)
                case .denied: self.approval = .denied
                case .expired, .consumed, .unknown, .pending: self.approval = .expired
                case .failed:
                    self.approval = .failed(answer.message ?? String(localized: "The Mac could not add this watch."))
                }
            } catch is CancellationError {
                return
            } catch {
                guard let self, !Task.isCancelled else { return }
                self.approval = .failed(CompanionBridgeClient.describe(error))
            }
        }
    }

    func cancelApproval() {
        approvalTask?.cancel()
        approvalTask = nil
        approval = .idle
    }
}

// MARK: - Views

/// The first screen of an unpaired watch.
struct WatchPairingView: View {
    @EnvironmentObject private var model: WatchModel
    @EnvironmentObject private var autoPair: WatchAutoPairModel
    @Binding var path: [WatchPairRoute]

    var body: some View {
        List {
            Button {
                path.append(.find)
            } label: {
                Label("Find Mac", systemImage: "magnifyingglass")
                    .font(.headline)
            }
            .listItemTint(.blue)
            .accessibilityIdentifier("watch.findMac")
            Text("Finds Uncoil on this Wi-Fi. You allow the watch on the Mac.")
                .font(.caption2)
                .foregroundStyle(.secondary)
                .listRowBackground(Color.clear)
            NavigationLink(value: WatchPairRoute.other) {
                Label("Other Options", systemImage: "ellipsis.circle")
            }
            .accessibilityIdentifier("watch.otherOptions")
        }
        .navigationTitle("Pair")
    }
}

enum WatchPairRoute: Hashable {
    case find
    case approve(CompanionFoundMacRoute)
    case other
    case address
    case code
}

/// A found Mac as a navigation value.
struct CompanionFoundMacRoute: Hashable {
    var macID: String
    var macName: String
    var host: String
    var port: UInt16
    var supportsApproval: Bool

    init(_ mac: CompanionFoundMac) {
        macID = mac.macID
        macName = mac.macName
        host = mac.host
        port = mac.port
        supportsApproval = mac.supportsApproval
    }

    var mac: CompanionFoundMac {
        CompanionFoundMac(macID: macID, macName: macName, host: host, port: port, supportsApproval: supportsApproval)
    }
}

/// Scanning, and the Macs found so far.
struct WatchFindMacView: View {
    @EnvironmentObject private var model: WatchModel
    @EnvironmentObject private var autoPair: WatchAutoPairModel
    @Binding var path: [WatchPairRoute]

    var body: some View {
        List {
            status
                .listRowBackground(Color.clear)
            ForEach(autoPair.found) { mac in
                Button {
                    open(mac)
                } label: {
                    HStack(spacing: 8) {
                        Image(systemName: "desktopcomputer")
                            .foregroundStyle(Color.blue)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(mac.supportsApproval ? mac.macName : String(localized: "Older Uncoil"))
                                .font(.headline)
                                .lineLimit(2)
                            Text(mac.host)
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                                .minimumScaleFactor(0.8)
                            if !mac.supportsApproval {
                                Text("Pairs with a code")
                                    .font(.caption2)
                                    .foregroundStyle(.orange)
                                    .lineLimit(1)
                            }
                        }
                    }
                }
                .accessibilityIdentifier("watch.foundMac")
            }
            if !autoPair.isScanning {
                Button {
                    autoPair.startScan()
                } label: {
                    Label("Scan Again", systemImage: "arrow.clockwise")
                }
                .accessibilityIdentifier("watch.scanAgain")
                if autoPair.found.isEmpty {
                    NavigationLink(value: WatchPairRoute.other) {
                        Label("Other Options", systemImage: "ellipsis.circle")
                    }
                }
            }
        }
        .navigationTitle("Find Mac")
        .onAppear { if autoPair.scanState == .idle || autoPair.found.isEmpty && !autoPair.isScanning { autoPair.startScan() } }
        .onDisappear { autoPair.cancelScan() }
    }

    @ViewBuilder
    private var status: some View {
        switch autoPair.scanState {
        case .scanning(let progress):
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    ProgressView().frame(width: 18, height: 18)
                    Text("Looking for Macs…")
                        .font(.footnote.weight(.semibold))
                }
                ProgressView(value: progress.fraction)
                    .tint(.blue)
                if let label = autoPair.scanLabel {
                    Text(label)
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                }
            }
            .accessibilityElement(children: .combine)
        case .finished(let seconds):
            VStack(alignment: .leading, spacing: 2) {
                Text(autoPair.found.isEmpty ? "No Mac found" : "Pick your Mac")
                    .font(.footnote.weight(.semibold))
                Text(autoPair.found.isEmpty
                     ? String(localized: "Turn on Companion bridge in Uncoil › Settings › Watch & iPhone. The watch must be on the same Wi-Fi.")
                     : String(localized: "Scanned in \(String(format: "%.1f", seconds)) s."))
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        case .noNetwork:
            Text("This watch has no Wi-Fi address to scan from. Use Other Options to enter the Mac's address.")
                .font(.caption2)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        case .idle:
            EmptyView()
        }
    }

    private func open(_ mac: CompanionFoundMac) {
        autoPair.cancelScan()
        if mac.supportsApproval {
            path.append(.approve(CompanionFoundMacRoute(mac)))
        } else {
            model.useFoundMac(mac)
            path.append(.code)
        }
    }
}

/// "Approve on your Mac", with the code both screens show.
struct WatchApproveView: View {
    @EnvironmentObject private var autoPair: WatchAutoPairModel
    let mac: CompanionFoundMac

    var body: some View {
        ScrollView {
            VStack(spacing: 8) {
                content
            }
            .frame(maxWidth: .infinity)
        }
        .navigationTitle("Pair")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear { if autoPair.approval == .idle { autoPair.requestApproval(mac) } }
        .onDisappear {
            if case .approved = autoPair.approval { return }
            autoPair.cancelApproval()
        }
    }

    @ViewBuilder
    private var content: some View {
        switch autoPair.approval {
        case .idle, .asking:
            ProgressView()
            Text("Asking \(mac.macName)…")
                .font(.footnote)
                .multilineTextAlignment(.center)
        case .waiting(let code):
            Text("Approve on your Mac")
                .font(.headline)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
            Text(mac.macName)
                .font(.caption2)
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .truncationMode(.middle)
            Text(CompanionApprovalCode.grouped(code))
                .font(.system(size: 34, weight: .bold, design: .rounded).monospacedDigit())
                .foregroundStyle(Color.blue)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
                .accessibilityLabel("Code \(code.map(String.init).joined(separator: " "))")
                .accessibilityIdentifier("watch.approvalCode")
            Text("Allow it only if the Mac shows the same code.")
                .font(.caption2)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
            ProgressView()
                .padding(.top, 2)
        case .approved:
            Image(systemName: "checkmark.circle.fill")
                .font(.system(size: 34))
                .foregroundStyle(.green)
            Text("Paired")
                .font(.headline)
        case .denied:
            outcome(symbol: "xmark.circle.fill", tint: .red, title: String(localized: "Denied on the Mac"))
        case .expired:
            outcome(symbol: "clock.badge.xmark", tint: .orange, title: String(localized: "No answer in time"))
        case .failed(let message):
            outcome(symbol: "exclamationmark.triangle.fill", tint: .orange, title: message)
        }
    }

    @ViewBuilder
    private func outcome(symbol: String, tint: Color, title: String) -> some View {
        Image(systemName: symbol)
            .font(.system(size: 30))
            .foregroundStyle(tint)
        Text(title)
            .font(.footnote.weight(.semibold))
            .multilineTextAlignment(.center)
            .fixedSize(horizontal: false, vertical: true)
        Button("Try Again") { autoPair.requestApproval(mac) }
            .accessibilityIdentifier("watch.approveRetry")
    }
}

/// Manual address and the code keypad, for a Mac the scan cannot find.
struct WatchOtherOptionsView: View {
    @EnvironmentObject private var model: WatchModel
    @Binding var path: [WatchPairRoute]

    var body: some View {
        List {
            if let endpoint = model.endpoint {
                VStack(alignment: .leading, spacing: 2) {
                    Text(endpoint.macName).font(.headline).lineLimit(2)
                    Text("\(endpoint.host) · \(String(endpoint.port))")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }
                NavigationLink(value: WatchPairRoute.code) {
                    Label("Enter Code", systemImage: "number")
                }
            }
            NavigationLink(value: WatchPairRoute.address) {
                Label(model.endpoint == nil ? "Enter Address" : "Change Address", systemImage: "desktopcomputer")
            }
            Text("On the Mac: Uncoil › Settings › Watch & iPhone shows the address, the port and Show pairing code. The iPhone app can also send the address (Send to Watch).")
                .font(.caption2)
                .foregroundStyle(.secondary)
                .listRowBackground(Color.clear)
        }
        .navigationTitle("Other Options")
    }
}

#if DEBUG
/// Simulator automation for Debug builds only: `-uncoil-find-mac` opens Find
/// Mac on launch, and `-uncoil-pick-mac <name>` picks the Mac of that name as
/// soon as the scan finds it. Release builds contain none of this.
@MainActor
enum WatchAutomation {
    static var findOnLaunch: Bool { ProcessInfo.processInfo.arguments.contains("-uncoil-find-mac") }

    static var pickName: String? {
        let args = ProcessInfo.processInfo.arguments
        guard let index = args.firstIndex(of: "-uncoil-pick-mac"), index + 1 < args.count else { return nil }
        return args[index + 1]
    }

    static var navigate: (WatchPairRoute) -> Void = { _ in }
    private static var picked = false

    static func scanFinished(_ model: WatchAutoPairModel) {
        print("[uncoil-automation] scan finished: \(model.scanState) found=\(model.found.map { "\($0.macName)@\($0.host):\($0.port)" })")
        guard let name = pickName, !picked, let mac = model.found.first(where: { $0.macName == name }) else { return }
        picked = true
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 1_500_000_000)
            navigate(.approve(CompanionFoundMacRoute(mac)))
        }
    }
}
#endif
