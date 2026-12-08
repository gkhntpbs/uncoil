import XCTest
@testable import Uncoil

/// The MCP control plane's contract, stated as behaviour a client can rely
/// on — error codes, identity, capability discovery, pagination, cancellation
/// and idempotency — rather than as facts about one implementation.
///
/// Everything goes through `CapabilityRouter.handle`, the same entry the
/// socket server uses, with sessions played by `FakeAgentSessionControl`. A
/// refactor of the app, the runtime or the transport that changes what a
/// client sees fails here.
@MainActor
final class McpContractTests: XCTestCase {
    private var tempDir: URL!
    private var store: ProjectStore!
    private var sessionStore: SessionStore!
    private var settings: SettingsStore!
    private var router: CapabilityRouter!
    private var hub: AgentEventHub!
    private var caller: SessionRecord!
    private var child: SessionRecord!
    private var controls: [UUID: FakeAgentSessionControl] = [:]
    private var launched: [(record: SessionRecord, prompt: String?)] = []

    override func setUp() async throws {
        tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("uncoil-contract-\(UUID().uuidString)", isDirectory: true)
        store = ProjectStore(directory: tempDir)
        sessionStore = SessionStore()
        settings = SettingsStore(directory: tempDir)
        store.addProject(at: URL(fileURLWithPath: "/tmp/contract-demo"))
        let project = store.projects[0]
        caller = store.createSession(projectID: project.id, provider: .claude, accountID: nil, title: "claude: root")
        child = store.createSession(projectID: project.id, provider: .codex, accountID: nil, title: "codex: child")
        store.updateSession(child.id) { $0.parentSessionID = self.caller.id }
        child = store.sessions.first { $0.id == child.id }
        hub = AgentEventHub()
        router = CapabilityRouter(
            projectStore: store, sessionStore: sessionStore, settings: settings,
            audit: AuditLog(dataDirectory: tempDir), dataDirectory: tempDir)
        router.permissions = PermissionService(dataDirectory: tempDir)
        router.eventHub = hub
        controls = [:]
        router.sessionControl = { [unowned self] record in self.controls[record.id] }
        launched = []
        router.childLauncher = { [unowned self] record, prompt in self.launched.append((record, prompt)) }
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: tempDir)
    }

    // MARK: - Helpers

    private enum Signature { case valid, none, forged, borrowed(SessionRecord) }

    private func call(
        _ capability: String, _ action: String, _ args: [String: JSONValue] = [:],
        as session: SessionRecord? = nil, signature: Signature = .valid, version: Int = ControlProtocol.version
    ) async -> ControlEnvelope {
        let who = session ?? caller!
        let token: String?
        switch signature {
        case .valid: token = router.credentials.token(for: who.id)
        case .none: token = nil
        case .forged: token = "forged-token"
        case .borrowed(let other): token = router.credentials.token(for: other.id)
        }
        return await router.handle(ControlRequest(
            version: version, capability: capability, action: action, args: args,
            caller_session_id: who.id.uuidString, session_token: token))
    }

    private func sessions(_ action: String, _ args: [String: JSONValue] = [:],
                          signature: Signature = .valid) async -> ControlEnvelope {
        await call("uncoil_sessions", action, args, signature: signature)
    }

    private func target(_ record: SessionRecord, _ extra: [String: JSONValue] = [:]) -> [String: JSONValue] {
        extra.merging(["session_id": .string(record.id.uuidString)]) { current, _ in current }
    }

    private func data(_ envelope: ControlEnvelope, file: StaticString = #filePath, line: UInt = #line) -> [String: JSONValue] {
        XCTAssertTrue(envelope.ok, "\(String(describing: envelope.error))", file: file, line: line)
        return envelope.data?.objectValue ?? [:]
    }

    private func detail(_ envelope: ControlEnvelope, _ key: String) -> JSONValue? {
        envelope.error?.details?.objectValue?[key]
    }

    private func running(_ fake: FakeAgentSessionControl) -> FakeAgentSessionControl {
        controls[fake.sessionID] = fake
        return fake
    }

    private func publish(_ event: AgentEvent, to record: SessionRecord? = nil) {
        hub.publish(event, sessionID: (record ?? child).id, provider: .codex)
    }

    private func message(_ id: String, _ text: String) -> AgentItem {
        AgentItem(id: id, kind: .agentMessage(text: text), status: .completed, native: nil)
    }

    // MARK: - Invalid requests

    // MARK: - Project context

    func testContextReturnsOnlyTheCallersProjectHosts() async {
        let project = store.projects[0]
        store.addProject(at: URL(fileURLWithPath: "/tmp/contract-other"))
        let other = store.projects.first { $0.id != project.id }!
        store.saveSSHHost(SSHHost(alias: "staging-api", hostName: "10.0.0.5", user: "deploy", port: 22,
                                  note: "Staging environment", origin: .uncoil))
        store.saveSSHHost(SSHHost(alias: "production-api", origin: .system))
        store.setSSHHost("staging-api", associated: true, with: project.id)
        store.setSSHHost("production-api", associated: true, with: other.id)

        let body = data(await call("uncoil_projects", "context"))
        let hosts = body["ssh_hosts"]?.arrayValue ?? []
        XCTAssertEqual(hosts.compactMap { $0.objectValue?["alias"]?.stringValue }, ["staging-api"])
        XCTAssertEqual(hosts.first?.objectValue?["connect"]?.stringValue, "ssh staging-api")
        let context = body["context"]?.stringValue ?? ""
        XCTAssertTrue(context.contains("- staging-api — Staging environment (deploy@10.0.0.5:22)"), context)
        XCTAssertFalse(context.contains("production-api"), context)

        // A project with nothing to say answers null, not an empty heading.
        store.setSSHHost("staging-api", associated: false, with: project.id)
        let empty = data(await call("uncoil_projects", "context"))
        XCTAssertEqual(empty["context"], .null)
        XCTAssertEqual(empty["ssh_hosts"]?.arrayValue?.count, 0)
    }

    func testContextNeedsAResolvableCaller() async {
        let envelope = await call("uncoil_projects", "context", signature: .forged)
        XCTAssertFalse(envelope.ok)
    }

    func testUnknownCapabilityAndActionAreInvalidAndSayWhatIsValid() async {
        let capability = await call("uncoil_nope", "list")
        XCTAssertEqual(capability.error?.code, "INVALID_ACTION")
        XCTAssertNotNil(detail(capability, "valid_capabilities"))

        let action = await sessions("teleport")
        XCTAssertEqual(action.error?.code, "INVALID_ACTION")
        XCTAssertTrue(detail(action, "valid_actions")?.arrayValue?.contains(.string("submit")) ?? false)
    }

    func testANewerRequestVersionIsRefusedNotMisread() async {
        let envelope = await call("uncoil_sessions", "list", version: ControlProtocol.version + 1)
        XCTAssertEqual(envelope.error?.code, "UNSUPPORTED_VERSION")
        XCTAssertEqual(detail(envelope, "server_version"), .int(ControlProtocol.version))
    }

    func testAMinimalOrOlderRequestIsStillRead() throws {
        let decoded = try JSONDecoder().decode(
            ControlRequest.self, from: Data(#"{"capability":"uncoil_system","action":"status"}"#.utf8))
        XCTAssertEqual(decoded.version, 1)
        XCTAssertEqual(decoded.args, [:])
        XCTAssertNil(decoded.session_token)
        XCTAssertFalse(decoded.request_id.isEmpty)
    }

    func testUnknownSession() async {
        let envelope = await sessions("timeline", ["session_id": .string(UUID().uuidString)])
        XCTAssertEqual(envelope.error?.code, "UNKNOWN_SESSION")
    }

    // MARK: - Identity

    func testAForgedTokenGetsNothingNotEvenReads() async {
        let envelope = await sessions("list", signature: .forged)
        XCTAssertEqual(envelope.error?.code, "IDENTITY_UNVERIFIED")
        XCTAssertEqual(detail(envelope, "reason"), .string("mismatch"))
    }

    func testAnotherSessionsTokenDoesNotProveThisOne() async {
        _ = running(.structured(child.id))
        let envelope = await sessions("submit", target(child, ["input": .string("hi")]),
                                      signature: .borrowed(child))
        XCTAssertEqual(envelope.error?.code, "IDENTITY_UNVERIFIED")
        XCTAssertEqual(controls[child.id]?.submitted, [])
    }

    func testAnUnverifiedCallerMayReadButNotAct() async {
        let fake = running(.structured(child.id))
        let read = await sessions("list", signature: .none)
        XCTAssertTrue(read.ok)

        let act = await sessions("submit", target(child, ["input": .string("hi")]), signature: .none)
        XCTAssertEqual(act.error?.code, "IDENTITY_UNVERIFIED")
        XCTAssertEqual(detail(act, "reason"), .string("unverified"))
        XCTAssertEqual(fake.submitted, [], "an unverified call must not reach the session")
    }

    func testACallWithNoCallerCannotAct() async {
        _ = running(.structured(child.id))
        let envelope = await router.handle(ControlRequest(
            capability: "uncoil_sessions", action: "submit",
            args: target(child, ["input": .string("hi")])))
        XCTAssertEqual(envelope.error?.code, "UNKNOWN_SESSION")
        XCTAssertEqual(controls[child.id]?.submitted, [])
    }

    func testDescribeNeedsNoCallerAndReportsTheCallersStanding() async {
        let anonymous = await router.handle(ControlRequest(capability: "uncoil_system", action: "describe"))
        let body = data(anonymous)
        XCTAssertEqual(body["protocol"]?.objectValue?["version"], .int(ControlProtocol.version))
        XCTAssertEqual(body["caller"]?.objectValue?["verification"], .string("anonymous"))

        let verified = data(await call("uncoil_system", "describe"))
        XCTAssertEqual(verified["caller"]?.objectValue?["verification"], .string("verified"))
        XCTAssertEqual(verified["caller"]?.objectValue?["may_act"], .bool(true))
    }

    func testEveryActionIsClassifiedAsReadOrEffect() async {
        let body = data(await call("uncoil_system", "describe"))
        var kinds: [String: String] = [:]
        for capability in body["capabilities"]?.arrayValue ?? [] {
            let name = capability.objectValue?["name"]?.stringValue ?? ""
            for action in capability.objectValue?["actions"]?.arrayValue ?? [] {
                let object = action.objectValue ?? [:]
                kinds["\(name).\(object["name"]?.stringValue ?? "")"] = object["kind"]?.stringValue
            }
        }
        XCTAssertEqual(kinds["uncoil_sessions.timeline"], "read")
        XCTAssertEqual(kinds["uncoil_sessions.events"], "read")
        XCTAssertEqual(kinds["uncoil_sessions.submit"], "effect")
        XCTAssertEqual(kinds["uncoil_sessions.create_session"], "effect")
        XCTAssertEqual(kinds["uncoil_sessions.respond_approval"], "effect")
        XCTAssertEqual(kinds["uncoil_agents.list"], "read")
        XCTAssertEqual(kinds["uncoil_projects.context"], "read")
        // The read table may only name actions that exist.
        for (capability, reads) in HelpRegistry.readActions {
            let actions = Set(HelpRegistry.actions(for: capability))
            XCTAssertTrue(reads.isSubset(of: actions), "\(capability): \(reads.subtracting(actions))")
        }
    }

    // MARK: - Project notes

    /// Seeds the caller's project with one visible note (with a hidden block)
    /// and one note hidden from agents.
    private func seedNotes() throws -> (visible: ProjectNote, hidden: ProjectNote, hiddenBlock: NoteBlock) {
        let notes = ProjectNotesStore(projectID: caller.projectID, dataDirectory: tempDir, saveDelay: .zero)
        let secretBlock = NoteBlock(kind: .text("internal remark"), agentVisible: false)
        var visible = try notes.create(title: "Staging", blocks: [
            NoteBlock(kind: .field(label: "API base", value: "https://staging.example.com", monospaced: true)),
            secretBlock,
        ])
        visible.tags = ["env"]
        try notes.update(visible)
        var hidden = try notes.create(title: "Private plan", blocks: [NoteBlock(kind: .text("not for agents"))])
        hidden.agentVisible = false
        try notes.update(hidden)
        notes.flush()
        return (notes.note(id: visible.id)!, hidden, secretBlock)
    }

    func testNotesAreReadOnlyCallerProjectAndHideWhatTheUserHid() async throws {
        let seeded = try seedNotes()

        let list = data(await call("uncoil_projects", "list_notes"))
        let ids = list["notes"]?.arrayValue?.compactMap { $0.objectValue?["id"]?.stringValue } ?? []
        XCTAssertEqual(ids, [seeded.visible.id.uuidString], "a hidden note is not listed")

        let tagged = data(await call("uncoil_projects", "list_notes", ["tag": .string("ENV")]))
        XCTAssertEqual(tagged["notes"]?.arrayValue?.count, 1)
        let none = data(await call("uncoil_projects", "list_notes", ["query": .string("zzzz")]))
        XCTAssertEqual(none["notes"]?.arrayValue?.count, 0)

        let note = data(await call("uncoil_projects", "get_note", ["note_id": .string(seeded.visible.id.uuidString)]))
        let content = note["external_content"]?.objectValue?["content"]?.objectValue
        XCTAssertEqual(content?["source"]?.stringValue, "project_note")
        let blocks = content?["blocks"]?.arrayValue ?? []
        XCTAssertEqual(blocks.count, 1, "a hidden block is left out")
        XCTAssertEqual(blocks.first?.objectValue?["value"]?.stringValue, "https://staging.example.com")
        XCTAssertNotNil(note["external_content"]?.objectValue?["note"], "user-written text is marked untrusted")

        let hidden = await call("uncoil_projects", "get_note", ["note_id": .string(seeded.hidden.id.uuidString)])
        XCTAssertEqual(hidden.error?.code, ControlErrorCode.invalidArgument.rawValue,
                       "a hidden note answers like an unknown one")

        let elsewhere = await call("uncoil_projects", "list_notes", ["project_id": .string(UUID().uuidString)])
        XCTAssertEqual(elsewhere.error?.code, ControlErrorCode.permissionDenied.rawValue)
    }

    func testNotesNeedTheirGrant() async throws {
        _ = try seedNotes()
        store.updateSession(caller.id) { $0.capabilities = ["projects.read"] }
        let refused = await call("uncoil_projects", "list_notes")
        XCTAssertEqual(refused.error?.code, ControlErrorCode.capabilityDisabled.rawValue)
        XCTAssertTrue(PolicyEngine.defaultGrants.contains("notes.read"))
    }

    func testNotesAreReadsAndHaveNoWriteAction() async {
        XCTAssertTrue(HelpRegistry.projects.isRead("list_notes"))
        XCTAssertTrue(HelpRegistry.projects.isRead("get_note"))
        XCTAssertFalse(HelpRegistry.projects.actionNames.contains { $0.contains("note") && !["list_notes", "get_note"].contains($0) })
        XCTAssertTrue(CapabilityCatalog.all.contains { $0.key == "notes.read" })
    }

    // MARK: - Vault

    private struct VaultFixture {
        let store: VaultStore
        let ask: VaultItem
        let open: VaultItem
        let never: VaultItem
        let totp: VaultItem
    }

    private let vaultSecret = "s3cret-value-for-contract"

    private func seedVault(grants: [String] = ["vault.list", "vault.read"]) -> VaultFixture {
        let store = VaultStore(projectID: caller.projectID, dataDirectory: tempDir, backend: InMemoryVaultBackend())
        router.vaultStoreProvider = { _ in store }
        let askField = VaultField(label: "Password", kind: .password)
        let ask = VaultItem(title: "Staging admin", username: "qa-admin", fields: [askField], agentAccess: .ask)
        store.add(ask, values: [askField.id: vaultSecret])
        let openField = VaultField(label: "Key", kind: .secret)
        let open = VaultItem(title: "Test key", kind: .apiKey, fields: [openField], agentAccess: .projectSessions)
        store.add(open, values: [openField.id: vaultSecret])
        let neverField = VaultField(label: "Password", kind: .password)
        let never = VaultItem(title: "Production root", fields: [neverField], agentAccess: .never)
        store.add(never, values: [neverField.id: vaultSecret])
        let codeField = VaultField(label: "2FA", kind: .totp)
        let totp = VaultItem(title: "Admin 2FA", fields: [codeField], agentAccess: .projectSessions)
        store.add(totp, values: [codeField.id: "GEZDGNBVGY3TQOJQGEZDGNBVGY3TQOJQ"])
        let base = Array(PolicyEngine.defaultGrants)
        store.updateSession(caller.id, in: self.store, capabilities: base + grants)
        return VaultFixture(store: store, ask: ask, open: open, never: never, totp: totp)
    }

    private func encoded(_ envelope: ControlEnvelope) -> String {
        String(data: (try? JSONEncoder().encode(envelope)) ?? Data(), encoding: .utf8) ?? ""
    }

    func testVaultIsOptInAndGetIsAnEffect() async {
        let body = data(await call("uncoil_system", "describe"))
        var kinds: [String: String] = [:]
        for capability in body["capabilities"]?.arrayValue ?? [] {
            let name = capability.objectValue?["name"]?.stringValue ?? ""
            for action in capability.objectValue?["actions"]?.arrayValue ?? [] {
                let object = action.objectValue ?? [:]
                kinds["\(name).\(object["name"]?.stringValue ?? "")"] = object["kind"]?.stringValue
            }
        }
        XCTAssertEqual(kinds["uncoil_vault.list"], "read")
        XCTAssertEqual(kinds["uncoil_vault.inspect"], "read")
        XCTAssertEqual(kinds["uncoil_vault.get"], "effect")
        XCTAssertEqual(kinds["uncoil_vault.totp"], "effect")
        XCTAssertEqual(kinds["uncoil_projects.list_notes"], "read")

        // Default grants see nothing.
        let fixture = seedVault(grants: [])
        let refused = await call("uncoil_vault", "list")
        XCTAssertEqual(refused.error?.code, ControlErrorCode.capabilityDisabled.rawValue)
        let get = await call("uncoil_vault", "get", ["item_id": .string(fixture.open.id.uuidString), "field_label": .string("Key")])
        XCTAssertEqual(get.error?.code, ControlErrorCode.capabilityDisabled.rawValue)
    }

    func testVaultListIsMetadataOnlyAndHidesNeverItems() async {
        let fixture = seedVault()
        let envelope = await call("uncoil_vault", "list")
        let items = data(envelope)["items"]?.arrayValue ?? []
        let titles = items.compactMap { $0.objectValue?["title"]?.stringValue }.sorted()
        XCTAssertEqual(titles, ["Admin 2FA", "Staging admin", "Test key"])
        XCTAssertFalse(encoded(envelope).contains(vaultSecret), "list never carries a value")
        let open = items.first { $0.objectValue?["id"]?.stringValue == fixture.open.id.uuidString }
        XCTAssertEqual(open?.objectValue?["accessible_without_asking"], .bool(true))

        let hidden = await call("uncoil_vault", "get", ["item_id": .string(fixture.never.id.uuidString), "field_label": .string("Password")])
        XCTAssertEqual(hidden.error?.code, ControlErrorCode.invalidArgument.rawValue,
                       "a never-shared item answers like an unknown one")
    }

    func testAProjectSessionsItemIsReadAndRecordedWithoutItsValue() async throws {
        let fixture = seedVault()
        let envelope = await call("uncoil_vault", "get", [
            "item_id": .string(fixture.open.id.uuidString), "field_label": .string("key"),
        ])
        let body = data(envelope)
        XCTAssertEqual(body["external_content"]?.objectValue?["value"]?.stringValue, vaultSecret)
        XCTAssertNotNil(body["handling"])
        XCTAssertEqual(fixture.store.reads(for: fixture.open.id).first?.outcome, .allowed)
        let trail = try String(contentsOf: fixture.store.readsURL, encoding: .utf8)
        XCTAssertFalse(trail.contains(vaultSecret))
        XCTAssertNotNil(fixture.store.item(id: fixture.open.id)?.lastAgentReadAt)
    }

    func testAnUnverifiedCallerCannotReadAValue() async {
        let fixture = seedVault()
        let envelope = await call("uncoil_vault", "get", [
            "item_id": .string(fixture.open.id.uuidString), "field_label": .string("Key"),
        ], signature: .none)
        XCTAssertEqual(envelope.error?.code, ControlErrorCode.identityUnverified.rawValue)
        XCTAssertTrue(fixture.store.reads.isEmpty)
    }

    func testAnAskItemWaitsForTheUser() async throws {
        let fixture = seedVault()
        let permissions = try XCTUnwrap(router.permissions)
        let args: [String: JSONValue] = [
            "item_id": .string(fixture.ask.id.uuidString), "field_label": .string("Password"),
            "reason": .string("log in to staging"), "timeout_s": .int(5),
        ]
        async let pending = call("uncoil_vault", "get", args)
        var request: PermissionRequest?
        for _ in 0..<50 where request == nil {
            try await Task.sleep(nanoseconds: 20_000_000)
            request = permissions.pending().first { $0.grantKey == VaultPolicy.approvalKey }
        }
        let asked = try XCTUnwrap(request, "an approval request appears")
        XCTAssertEqual(asked.targetSessionID, VaultPolicy.approvalTarget(itemID: fixture.ask.id))
        XCTAssertTrue(asked.note?.contains("log in to staging") == true)
        XCTAssertFalse(asked.note?.contains(vaultSecret) == true)
        permissions.grant(id: asked.id, scope: .once)
        let answered = await pending
        XCTAssertEqual(data(answered)["external_content"]?.objectValue?["value"]?.stringValue, vaultSecret)
        XCTAssertEqual(fixture.store.reads(for: fixture.ask.id).first?.outcome, .approved)

        // A one-time approval is used up.
        XCTAssertFalse(permissions.isGranted(from: caller.id.uuidString,
                                             to: VaultPolicy.approvalTarget(itemID: fixture.ask.id),
                                             key: VaultPolicy.approvalKey))
    }

    func testADeniedAskIsRefused() async throws {
        let fixture = seedVault()
        let permissions = try XCTUnwrap(router.permissions)
        async let pending = call("uncoil_vault", "get", [
            "item_id": .string(fixture.ask.id.uuidString), "field_label": .string("Password"), "timeout_s": .int(5),
        ])
        var request: PermissionRequest?
        for _ in 0..<50 where request == nil {
            try await Task.sleep(nanoseconds: 20_000_000)
            request = permissions.pending().first
        }
        permissions.deny(id: try XCTUnwrap(request).id)
        let answered = await pending
        XCTAssertEqual(answered.error?.code, ControlErrorCode.permissionDenied.rawValue)
        XCTAssertFalse(encoded(answered).contains(vaultSecret))
        XCTAssertEqual(fixture.store.reads(for: fixture.ask.id).first?.outcome, .denied)
    }

    func testAnUnansweredAskTimesOut() async {
        let fixture = seedVault()
        let answered = await call("uncoil_vault", "get", [
            "item_id": .string(fixture.ask.id.uuidString), "field_label": .string("Password"), "timeout_s": .int(0),
        ])
        XCTAssertEqual(answered.error?.code, ControlErrorCode.timeout.rawValue)
    }

    func testTotpHandsOutACodeNeverTheSeed() async {
        let fixture = seedVault()
        let seedRead = await call("uncoil_vault", "get", [
            "item_id": .string(fixture.totp.id.uuidString), "field_label": .string("2FA"),
        ])
        XCTAssertEqual(seedRead.error?.code, ControlErrorCode.invalidArgument.rawValue)
        let code = data(await call("uncoil_vault", "totp", ["item_id": .string(fixture.totp.id.uuidString)]))
        XCTAssertEqual(code["code"]?.stringValue?.count, 6)
        XCTAssertNotNil(code["valid_for_s"]?.intValue)
    }

    func testVaultAnswersAreNeverReplayedFromTheIdempotencyLedger() async {
        let fixture = seedVault()
        let args: [String: JSONValue] = [
            "item_id": .string(fixture.open.id.uuidString), "field_label": .string("Key"),
            "idempotency_key": .string("k1"),
        ]
        _ = await call("uncoil_vault", "get", args)
        _ = await call("uncoil_vault", "get", args)
        XCTAssertEqual(fixture.store.reads(for: fixture.open.id).count, 2, "each call is its own recorded read")
    }

    func testTheMcpEnvironmentCarriesATokenOnlyThatSessionVerifies() {
        let credentials = SessionCredentials(directory: tempDir)
        let environment = ControlProtocol.mcpEnvironment(for: caller, socketPath: "/tmp/x.sock", credentials: credentials)
        let token = environment[ControlProtocol.Environment.sessionToken] ?? ""
        XCTAssertEqual(environment[ControlProtocol.Environment.sessionID], caller.id.uuidString)
        XCTAssertTrue(credentials.verify(token, for: caller.id))
        XCTAssertFalse(credentials.verify(token, for: child.id))
        // The secret persists: a session launched before a restart still proves itself.
        XCTAssertTrue(SessionCredentials(directory: tempDir).verify(token, for: caller.id))
    }

    // MARK: - Capability discovery

    func testAStructuredSessionAdvertisesStructuredOperations() async {
        _ = running(.structured(child.id))
        let body = data(await sessions("capabilities", target(child)))
        let supported = Set((body["supported"]?.arrayValue ?? []).compactMap(\.stringValue))
        XCTAssertEqual(body["runtime"], .string("structured"))
        XCTAssertTrue(supported.isSuperset(of: ["timeline", "events", "submit", "interrupt", "respond_approval"]))
        XCTAssertFalse(supported.contains("send_raw"))
        XCTAssertEqual(body["operations"]?.objectValue?["submit"]?.objectValue?["via"], .string("structured"))
    }

    func testATerminalSessionAdvertisesTerminalOperations() async {
        _ = running(.terminal(child.id))
        let body = data(await sessions("capabilities", target(child)))
        let supported = Set((body["supported"]?.arrayValue ?? []).compactMap(\.stringValue))
        XCTAssertEqual(body["runtime"], .string("terminal"))
        XCTAssertEqual(supported, ["read_output", "submit", "interrupt", "send_raw"])
        XCTAssertNotNil(body["operations"]?.objectValue?["timeline"]?.objectValue?["reason"]?.stringValue)
    }

    func testAStoppedSessionAdvertisesResumeOnlyWhenItHasAConversation() async {
        let before = data(await sessions("capabilities", target(child)))
        XCTAssertEqual(before["running"], .bool(false))
        XCTAssertEqual(before["supported"], .array([]))

        store.updateSession(child.id) { $0.providerSessionID = "thread-1" }
        let after = data(await sessions("capabilities", target(child)))
        XCTAssertEqual(after["supported"], .array([.string("resume")]))
    }

    func testAnOperationTheSessionLacksIsUnsupportedNotFailed() async {
        _ = running(.terminal(child.id))
        let approval = await sessions("respond_approval", target(child, [
            "approval_id": .string("a1"), "decision": .string("accept"),
        ]))
        // The approval grant is checked first; give it so the capability is what answers.
        XCTAssertEqual(approval.error?.code, "PERMISSION_REQUIRED")
        grantCaller("sessions.approve")
        let unsupported = await sessions("respond_approval", target(child, [
            "approval_id": .string("a1"), "decision": .string("accept"),
        ]))
        XCTAssertEqual(unsupported.error?.code, "UNSUPPORTED_CAPABILITY")
        XCTAssertNotNil(detail(unsupported, "supported"))

        let timeline = await sessions("timeline", target(child))
        XCTAssertEqual(timeline.error?.code, "UNSUPPORTED_CAPABILITY")
    }

    // MARK: - Effects

    func testAStaleSessionIsReportedAsNotRunning() async {
        let envelope = await sessions("submit", target(child, ["input": .string("hi")]))
        XCTAssertEqual(envelope.error?.code, "SESSION_NOT_RUNNING")
        XCTAssertEqual(detail(envelope, "next"), .string("create_session"))
    }

    func testAnAgentThatIsNotReadyIsRetryable() async {
        let fake = running(.structured(child.id))
        fake.isReady = false
        let envelope = await sessions("submit", target(child, ["input": .string("hi")]))
        XCTAssertEqual(envelope.error?.code, "PROVIDER_UNAVAILABLE")
        XCTAssertEqual(envelope.error?.retryable, true)
    }

    func testASuccessfulStructuredSubmitCanBeFollowedThroughEvents() async {
        let fake = running(.structured(child.id))
        publish(.sessionBound(providerSessionID: "thread-1"))
        fake.onSubmit = { [unowned self] prompt in
            self.publish(.turnStarted(turnID: "t1"))
            self.publish(.itemCompleted(self.message("m1", "echo: \(prompt)")))
            self.publish(.turnCompleted(turnID: "t1", outcome: .completed))
        }
        let submitted = data(await sessions("submit", target(child, ["input": .string("hello")])))
        XCTAssertEqual(submitted["accepted"], .bool(true))
        XCTAssertEqual(submitted["via"], .string("structured"))
        XCTAssertEqual(submitted["after_sequence"], .int(1))
        XCTAssertEqual(fake.submitted, ["hello"])

        let events = data(await sessions("events", target(child, ["after_sequence": .int(1)])))
        let types = (events["events"]?.arrayValue ?? [])
            .compactMap { $0.objectValue?["event"]?.objectValue?["type"]?.stringValue }
        XCTAssertEqual(types, ["turn_started", "item_completed", "turn_completed"])
        XCTAssertEqual(events["next_after_sequence"], .int(4))
        XCTAssertEqual(events["gap"], .bool(false))
    }

    func testASessionCannotSubmitToItself() async {
        _ = running(.structured(caller.id))
        let envelope = await sessions("submit", target(caller, ["input": .string("hi")]))
        XCTAssertEqual(envelope.error?.code, "INVALID_RELATIONSHIP")
    }

    func testSubmittedInputLosesTerminalControlCharacters() async {
        let fake = running(.terminal(child.id))
        _ = await sessions("submit", target(child, ["input": .string("\u{1B}[31mhi\u{9B}2J\u{7F}")]))
        XCTAssertEqual(fake.submitted, ["[31mhi2J"])
    }

    func testInterruptReachesTheSession() async {
        let fake = running(.structured(child.id))
        let body = data(await sessions("interrupt", target(child)))
        XCTAssertEqual(body["via"], .string("structured"))
        XCTAssertEqual(fake.interrupts, 1)
    }

    func testAnsweringApprovalsNeedsItsOwnGrantAndAnOfferedDecision() async {
        let fake = running(.structured(child.id))
        fake.pendingApprovalIDs = ["a1"]
        publish(.approvalRequested(AgentApproval(
            id: "a1", kind: .command, title: "rm -rf build", detail: nil,
            decisions: ["accept", "decline"], native: nil)))

        let required = await sessions("respond_approval", target(child, [
            "approval_id": .string("a1"), "decision": .string("accept"),
        ]))
        XCTAssertEqual(required.error?.code, "PERMISSION_REQUIRED")
        XCTAssertEqual(detail(required, "grant_key"), .string("sessions.approve"))

        let request = router.permissions!.request(
            grantKey: "sessions.approve", from: caller.id.uuidString, target: child.id.uuidString)
        router.permissions!.grant(id: request.id)
        let invalid = await sessions("respond_approval", target(child, [
            "approval_id": .string("a1"), "decision": .string("maybe"),
        ]))
        XCTAssertEqual(invalid.error?.code, "INVALID_ARGUMENT")
        XCTAssertEqual(detail(invalid, "valid_decisions"), .array([.string("accept"), .string("decline")]))

        let answered = data(await sessions("respond_approval", target(child, [
            "approval_id": .string("a1"), "decision": .string("accept"),
        ])))
        XCTAssertEqual(answered["answered"], .bool(true))
        XCTAssertEqual(fake.answers.map(\.decision), ["accept"])
    }

    func testPermissionDeniedForAnUnrelatedSessionWithoutControlAll() async {
        store.updateSession(caller.id) {
            $0.capabilities = Array(PolicyEngine.defaultGrants.subtracting(["sessions.control_all"]))
        }
        let stranger = store.createSession(projectID: store.projects[0].id, provider: .codex, accountID: nil, title: "x")
        _ = running(.structured(stranger.id))
        let envelope = await sessions("submit", target(stranger, ["input": .string("hi")]))
        XCTAssertEqual(envelope.error?.code, "PERMISSION_REQUIRED")
        XCTAssertEqual(detail(envelope, "grant_key"), .string("sessions.control"))
    }

    func testResumeStartsAStoppedSessionBackInItsConversation() async {
        store.updateSession(child.id) { $0.providerSessionID = "thread-1" }
        let body = data(await sessions("resume", target(child, ["input": .string("carry on")])))
        XCTAssertEqual(body["provider_session_id"], .string("thread-1"))
        XCTAssertEqual(launched.map(\.record.id), [child.id])
        XCTAssertEqual(launched.first?.prompt, "carry on")

        _ = running(.structured(child.id))
        let again = await sessions("resume", target(child))
        XCTAssertEqual(again.error?.code, "INVALID_STATE_TRANSITION")
    }

    // MARK: - Idempotency

    func testAnEffectWithAnIdempotencyKeyRunsOnce() async {
        let fake = running(.structured(child.id))
        let args = target(child, ["input": .string("once"), "idempotency_key": .string("k1")])
        let first = await sessions("submit", args)
        let retry = await sessions("submit", args)
        XCTAssertTrue(first.ok && retry.ok)
        XCTAssertEqual(fake.submitted, ["once"])
        XCTAssertTrue(retry.warnings.contains { $0.hasPrefix("idempotent_replay") })
        XCTAssertNotEqual(first.request_id, retry.request_id)

        let conflict = await sessions("submit", target(child, [
            "input": .string("twice"), "idempotency_key": .string("k1"),
        ]))
        XCTAssertEqual(conflict.error?.code, "IDEMPOTENCY_CONFLICT")
        XCTAssertEqual(fake.submitted, ["once"])
    }

    func testARetryableFailureIsNotRememberedUnderItsKey() async {
        let fake = running(.structured(child.id))
        fake.isReady = false
        let args = target(child, ["input": .string("x"), "idempotency_key": .string("k2")])
        let first = await sessions("submit", args)
        XCTAssertEqual(first.error?.code, "PROVIDER_UNAVAILABLE")
        fake.isReady = true
        let second = await sessions("submit", args)
        XCTAssertTrue(second.ok)
        XCTAssertEqual(fake.submitted, ["x"])
    }

    // MARK: - Timeline and events

    func testTimelinePagesBackwardsFromTheNewestItem() async {
        _ = running(.structured(child.id))
        for index in 1...5 { publish(.itemCompleted(message("m\(index)", "text \(index)"))) }

        func ids(_ body: [String: JSONValue]) -> [String] {
            (body["items"]?.arrayValue ?? []).compactMap { $0.objectValue?["id"]?.stringValue }
        }
        let first = data(await sessions("timeline", target(child, ["limit": .int(2)])))
        XCTAssertEqual(ids(first), ["m4", "m5"])
        XCTAssertEqual(first["has_more"], .bool(true))
        XCTAssertEqual(first["state"]?.objectValue?["item_count"], .int(5))

        let second = data(await sessions("timeline", target(child, [
            "limit": .int(2), "before_item_id": first["next_before_item_id"] ?? .null,
        ])))
        XCTAssertEqual(ids(second), ["m2", "m3"])

        let last = data(await sessions("timeline", target(child, [
            "limit": .int(2), "before_item_id": second["next_before_item_id"] ?? .null,
        ])))
        XCTAssertEqual(ids(last), ["m1"])
        XCTAssertEqual(last["has_more"], .bool(false))
    }

    func testATimelineOutlivesItsProcess() async {
        publish(.itemCompleted(message("m1", "done")))
        let body = data(await sessions("timeline", target(child)))
        XCTAssertEqual((body["items"]?.arrayValue ?? []).count, 1)
    }

    func testEventsReportAGapWhenTheCallerFellBehind() async {
        _ = running(.structured(child.id))
        for index in 0..<(AgentEventHub.recordLimit + 5) {
            publish(.itemDelta(itemID: "m", channel: .text, text: "\(index)"))
        }
        let behind = data(await sessions("events", target(child, ["limit": .int(1)])))
        XCTAssertEqual(behind["gap"], .bool(true))
        XCTAssertEqual(behind["oldest_sequence"], .int(6))

        let ahead = data(await sessions("events", target(child, ["after_sequence": .int(999_999)])))
        XCTAssertEqual(ahead["gap"], .bool(true), "a sequence from a replaced timeline must not be trusted")
    }

    func testAnEventsWaitReturnsAsSoonAsAnEventArrives() async {
        _ = running(.structured(child.id))
        let started = Date()
        let waiting = Task { await self.sessions("events", self.target(self.child, ["wait_s": .int(10)])) }
        try? await Task.sleep(nanoseconds: 200_000_000)
        publish(.turnStarted(turnID: "t1"))
        let body = data(await waiting.value)
        XCTAssertEqual((body["events"]?.arrayValue ?? []).count, 1)
        XCTAssertLessThan(Date().timeIntervalSince(started), 5)
    }

    func testAnEventsWaitEndsWhenTheSessionStops() async {
        _ = running(.structured(child.id))
        let waiting = Task { await self.sessions("events", self.target(self.child, ["wait_s": .int(10)])) }
        try? await Task.sleep(nanoseconds: 200_000_000)
        controls[child.id] = nil
        let body = data(await waiting.value)
        XCTAssertEqual(body["running"], .bool(false))
    }

    func testACancelledRequestStopsWaitingAndSaysSo() async {
        _ = running(.structured(child.id))
        let started = Date()
        let waiting = Task { await self.sessions("events", self.target(self.child, ["wait_s": .int(30)])) }
        try? await Task.sleep(nanoseconds: 200_000_000)
        waiting.cancel()
        let envelope = await waiting.value
        XCTAssertEqual(envelope.error?.code, "CANCELLED")
        XCTAssertLessThan(Date().timeIntervalSince(started), 5)
    }

    func testTheMcpServerWaitsForTheActionsOwnTimeout() {
        XCTAssertEqual(ControlProtocol.callTimeout(args: [:]), ControlProtocol.defaultTimeout)
        XCTAssertEqual(ControlProtocol.callTimeout(args: ["timeout_s": .int(120)]), 135)
        XCTAssertEqual(ControlProtocol.callTimeout(args: ["wait_s": .int(60)]), 75)
        XCTAssertEqual(ControlProtocol.callTimeout(args: ["timeout_s": .int(10_000)]), ControlProtocol.maximumTimeout)
    }

    // MARK: - Session creation

    private func grantCaller(_ grants: String...) {
        store.updateSession(caller.id) { $0.capabilities = Array(PolicyEngine.defaultGrants) + grants }
        caller = store.sessions.first { $0.id == caller.id }
    }

    func testCreateSessionCarriesEveryLaunchChoice() async {
        let account = settings.addAccount(provider: .codex, name: "Work")
        router.launchCapabilities = { provider in
            AgentLaunchCapabilities(
                efforts: [.init(id: "low", label: "low"), .init(id: "high", label: "high")],
                workingModes: AgentWorkingMode.options(for: provider))
        }
        let body = data(await sessions("create_session", [
            "provider": .string("codex"),
            "account_id": .string(account.id.uuidString),
            "model": .string("gpt-5.5"),
            "effort": .string("high"),
            "working_mode": .string("readOnly"),
            "initial_prompt": .string("Review the diff"),
            "title": .string("Reviewer"),
        ]))
        let id = UUID(uuidString: body["session_id"]?.stringValue ?? "")
        let record = store.sessions.first { $0.id == id }
        XCTAssertEqual(record?.provider, .codex)
        XCTAssertEqual(record?.accountID, account.id)
        XCTAssertEqual(record?.parentSessionID, caller.id)
        XCTAssertEqual(record?.launchSelection, AgentLaunchSelection(model: "gpt-5.5", effort: "high", workingMode: .readOnly))
        XCTAssertEqual(record?.title, "Reviewer")
        XCTAssertEqual(launched.first?.prompt, "Review the diff")
        XCTAssertEqual(body["launch"]?.objectValue?["effort"], .string("high"))
        XCTAssertEqual(body["child_session_id"], body["session_id"])
    }

    func testCreateSessionRefusesChoicesTheAgentDoesNotOffer() async {
        router.launchCapabilities = { _ in
            AgentLaunchCapabilities(efforts: [.init(id: "low", label: "low")])
        }
        let effort = await sessions("create_session", ["provider": .string("codex"), "effort": .string("ultra")])
        XCTAssertEqual(effort.error?.code, "INVALID_ARGUMENT")
        XCTAssertNotNil(detail(effort, "valid_efforts"))

        let mode = await sessions("create_session", ["provider": .string("codex"), "working_mode": .string("plan")])
        XCTAssertEqual(mode.error?.code, "INVALID_ARGUMENT")

        let claudeAccount = settings.addAccount(provider: .claude, name: "Personal")
        let account = await sessions("create_session", [
            "provider": .string("codex"), "account_id": .string(claudeAccount.id.uuidString),
        ])
        XCTAssertEqual(account.error?.code, "INVALID_ARGUMENT")

        let shell = await sessions("create_session", ["provider": .string("terminal")])
        XCTAssertEqual(shell.error?.code, "INVALID_ARGUMENT")
        XCTAssertTrue(launched.isEmpty)
    }

    func testCreateSessionReportsAnAgentThatIsNotInstalled() async {
        router.providerInstalled = { $0 != .gemini }
        let envelope = await sessions("create_session", ["provider": .string("gemini")])
        XCTAssertEqual(envelope.error?.code, "PROVIDER_UNAVAILABLE")
    }

    func testCreateSessionWithAKeyCreatesOneSession() async {
        let args: [String: JSONValue] = ["provider": .string("codex"), "idempotency_key": .string("job-1")]
        let first = data(await sessions("create_session", args))
        let retry = await sessions("create_session", args)
        XCTAssertEqual(retry.data?.objectValue?["session_id"], first["session_id"])
        XCTAssertEqual(retry.data?.objectValue?["idempotent_hit"], .bool(true))
        XCTAssertEqual(launched.count, 1)
    }

    func testCreateSessionNeverGrantsMoreThanTheCallerHolds() async {
        store.updateSession(caller.id) {
            $0.capabilities = ["projects.read", "sessions.read", "sessions.create_children"]
        }
        let body = data(await sessions("create_session", [
            "provider": .string("codex"),
            "capabilities": .array([.string("sessions.read"), .string("computer.foreground_control")]),
        ]))
        XCTAssertEqual(body["capabilities"], .array([.string("sessions.read")]))
    }

    // MARK: - Agents

    func testAgentsListAccountsAndInspectOffersLaunchOptions() async {
        let account = settings.addAccount(provider: .codex, name: "Work")
        router.launchCapabilities = { _ in
            AgentLaunchCapabilities(efforts: [.init(id: "high", label: "high")], defaultModelDetail: "gpt-5.5")
        }
        let list = data(await call("uncoil_agents", "list"))
        let codex = (list["agents"]?.arrayValue ?? [])
            .compactMap(\.objectValue).first { $0["provider"] == .string("codex") }
        XCTAssertTrue((codex?["accounts"]?.arrayValue ?? []).contains {
            $0.objectValue?["id"] == .string(account.id.uuidString)
        })
        XCTAssertFalse((list["agents"]?.arrayValue ?? []).contains {
            $0.objectValue?["provider"] == .string("terminal")
        })

        let inspect = data(await call("uncoil_agents", "inspect", ["provider": .string("codex")]))
        XCTAssertEqual(inspect["launch"]?.objectValue?["default_model"], .string("gpt-5.5"))

        let shell = await call("uncoil_agents", "inspect", ["provider": .string("terminal")])
        XCTAssertEqual(shell.error?.code, "INVALID_ARGUMENT")
    }
}

/// Cancellation across the real socket: an MCP client hanging up must end the
/// work it asked for, not leave it running until its own deadline.
@MainActor
final class ControlPlaneCancellationTests: XCTestCase {
    func testClosingTheConnectionCancelsTheRequest() async throws {
        // A short path: sockaddr_un has room for ~104 bytes.
        var projectRoot = URL(fileURLWithPath: #filePath)
        while projectRoot.path != "/" {
            projectRoot.deleteLastPathComponent()
            if FileManager.default.fileExists(atPath: projectRoot.appendingPathComponent(".git").path) { break }
        }
        let preferred = projectRoot
            .appendingPathComponent(".build-cache/s", isDirectory: true)
            .resolvingSymlinksInPath()
            .appendingPathComponent(String(UUID().uuidString.prefix(4)), isDirectory: true)
        let directory = try SocketTestDirectory.make(preferred: preferred, socketName: "control.sock")
        defer { try? FileManager.default.removeItem(at: directory) }

        let store = ProjectStore(directory: directory)
        store.addProject(at: URL(fileURLWithPath: "/tmp/cancel-demo"))
        let caller = store.createSession(projectID: store.projects[0].id, provider: .claude, accountID: nil, title: "c")
        let target = store.createSession(projectID: store.projects[0].id, provider: .codex, accountID: nil, title: "t")
        let router = CapabilityRouter(
            projectStore: store, sessionStore: SessionStore(),
            audit: AuditLog(dataDirectory: directory), dataDirectory: directory)
        let hub = AgentEventHub()
        router.eventHub = hub
        hub.publish(.turnStarted(turnID: nil), sessionID: target.id, provider: .codex)
        let fake = FakeAgentSessionControl.structured(target.id)
        var polls = 0
        router.sessionControl = { record in
            if record.id == target.id { polls += 1 }
            return record.id == target.id ? fake : nil
        }
        let path = directory.appendingPathComponent("control.sock").path
        let server = ControlPlaneServer(socketPath: path, router: router)
        try server.start()
        defer { server.stop() }

        let request = ControlRequest(
            capability: "uncoil_sessions", action: "events",
            args: ["session_id": .string(target.id.uuidString), "after_sequence": .int(1), "wait_s": .int(60)],
            caller_session_id: caller.id.uuidString,
            session_token: router.credentials.token(for: caller.id))
        let fd = try Self.connect(path)
        let line = try XCTUnwrap(Data.controlLine(request))
        _ = line.withUnsafeBytes { write(fd, $0.baseAddress, $0.count) }

        try await Task.sleep(nanoseconds: 600_000_000)
        XCTAssertGreaterThan(polls, 0, "the wait should be running")
        close(fd)
        try await Task.sleep(nanoseconds: 600_000_000)
        let afterClose = polls
        try await Task.sleep(nanoseconds: 600_000_000)
        XCTAssertEqual(polls, afterClose, "the wait kept polling after its client hung up")
    }

    private static func connect(_ path: String) throws -> Int32 {
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        withUnsafeMutableBytes(of: &address.sun_path) { raw in
            path.utf8CString.withUnsafeBytes { raw.copyMemory(from: $0) }
        }
        let result = withUnsafePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.connect(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        guard result == 0 else { throw POSIXError(.ECONNREFUSED) }
        return fd
    }
}

private extension VaultStore {
    func updateSession(_ id: UUID, in projects: ProjectStore, capabilities: [String]) {
        projects.updateSession(id) { $0.capabilities = capabilities }
    }
}
