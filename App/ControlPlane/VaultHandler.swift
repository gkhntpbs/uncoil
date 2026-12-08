import Foundation

/// `uncoil_vault`: the caller project's secrets.
///
/// `list` and `inspect` return metadata only and are reads. `get` and `totp`
/// return a value and are effects, so only a verified session reaches them.
/// Every value read passes `VaultPolicy`, asks the user when the item says
/// so, and is recorded in the item's read trail by id — the value itself is
/// never logged, cached, journalled or emitted as an event.
extension CapabilityRouter {
    /// The vault for a project: the app's live store, or one on the router's
    /// own directory when it runs on another (tests).
    func vaultStore(for projectID: UUID) -> VaultStore {
        if let vaultStoreProvider { return vaultStoreProvider(projectID) }
        if dataDirectory.standardizedFileURL == ProjectStore.defaultDirectory().standardizedFileURL {
            return VaultStore.shared(for: projectID)
        }
        return VaultStore(projectID: projectID, dataDirectory: dataDirectory, backend: InMemoryVaultBackend())
    }

    func handleVault(_ request: ControlRequest) async -> ControlEnvelope {
        guard let caller = caller(of: request) else {
            return .failure(request, code: .unknownSession, message: "caller session not found")
        }
        if let named = request.args["project_id"]?.stringValue,
           UUID(uuidString: named) != caller.projectID {
            return .failure(request, code: .permissionDenied,
                            message: "the vault is readable only for the caller's own project")
        }
        let grants = PolicyEngine.grants(for: caller)
        let store = vaultStore(for: caller.projectID)
        let projectID = caller.projectID.uuidString

        switch request.action {
        case "list":
            guard grants.contains(VaultPolicy.listGrant) else {
                return .failure(request, code: .capabilityDisabled, message: "\(VaultPolicy.listGrant) is not granted")
            }
            var items = store.items.filter(VaultPolicy.isListed)
            if let query = request.args["query"]?.stringValue, !query.isEmpty {
                items = items.filter {
                    FuzzyScore.matches(query: query, candidate: "\($0.title) \($0.username ?? "") \($0.url ?? "")")
                }
            }
            return .success(request, data: .object([
                "items": .array(items.map { Self.vaultItemJSON($0, caller: caller, grants: grants) }),
            ]), project_id: projectID)

        case "inspect":
            guard grants.contains(VaultPolicy.listGrant) else {
                return .failure(request, code: .capabilityDisabled, message: "\(VaultPolicy.listGrant) is not granted")
            }
            switch resolveItem(request, store: store) {
            case .failure(let envelope): return envelope
            case .success(let item):
                var data = Self.vaultItemJSON(item, caller: caller, grants: grants).objectValue ?? [:]
                data["external_content"] = TrustBoundary.wrap(.object([
                    "source": .string("vault_item_notes"),
                    "notes": .string(optional: item.notes),
                ]))
                return .success(request, data: .object(data), project_id: projectID)
            }

        case "get", "totp":
            return await readValue(request, caller: caller, grants: grants, store: store)

        default:
            return .failure(request, code: .invalidAction, message: "unsupported vault action")
        }
    }

    // MARK: - Reading a value

    private func readValue(
        _ request: ControlRequest, caller: SessionRecord, grants: Set<String>, store: VaultStore
    ) async -> ControlEnvelope {
        let item: VaultItem
        switch resolveItem(request, store: store) {
        case .failure(let envelope): return envelope
        case .success(let found): item = found
        }
        let field: VaultField
        if request.action == "totp" {
            let key = request.args["field_id"]?.stringValue
            guard let found = key.flatMap(item.field(idOrLabel:)) ?? item.fields.first(where: { $0.kind == .totp }),
                  found.kind == .totp else {
                return .failure(request, code: .invalidArgument, message: "this item has no one-time code field")
            }
            field = found
        } else {
            guard let key = request.args["field_id"]?.stringValue ?? request.args["field_label"]?.stringValue else {
                return .failure(request, code: .invalidArgument, message: "'field_id' or 'field_label' is required")
            }
            guard let found = item.field(idOrLabel: key) else {
                return .failure(request, code: .invalidArgument, message: "unknown field '\(key)'")
            }
            guard found.kind != .totp else {
                return .failure(request, code: .invalidArgument,
                                message: "a one-time code seed is never handed out; use the 'totp' action for the current code")
            }
            field = found
        }
        let reason = request.args["reason"]?.stringValue.map { String($0.prefix(200)) }
        func record(_ outcome: VaultReadRecord.Outcome) {
            store.recordAgentRead(
                itemID: item.id, fieldID: field.id, sessionID: caller.id,
                sessionTitle: caller.displayTitle, action: request.action, outcome: outcome
            )
            audit.record(
                requestID: request.request_id, callerSessionID: caller.id.uuidString,
                capability: request.capability, action: "\(request.action).read",
                target: nil, decision: outcome == .allowed || outcome == .approved ? "allow" : "deny",
                detail: "vault:\(item.id.uuidString)/\(field.id.uuidString) access=\(item.agentAccess.rawValue) outcome=\(outcome.rawValue)"
            )
        }

        var outcome = VaultReadRecord.Outcome.allowed
        switch VaultPolicy.authorizeRead(item: item, itemProjectID: store.projectID, caller: caller, grants: grants) {
        case .deny(let code, let message):
            record(.denied)
            return .failure(request, code: code, message: message)
        case .allow:
            break
        case .ask:
            guard let permissions else {
                return .failure(request, code: .controlPlaneUnavailable, message: "permission service unavailable")
            }
            let from = caller.id.uuidString
            let target = VaultPolicy.approvalTarget(itemID: item.id)
            if !permissions.isGranted(from: from, to: target, key: VaultPolicy.approvalKey) {
                let timeout = request.args["timeout_s"]?.doubleValue ?? 120
                guard timeout.isFinite, (0...300).contains(timeout) else {
                    return .failure(request, code: .invalidArgument, message: "timeout_s must be between 0 and 300")
                }
                let label = field.label.isEmpty ? field.kind.title : field.label
                let note = "\(item.title) · \(label)" + (reason.map { "\n\($0)" } ?? "")
                let created = permissions.request(
                    grantKey: VaultPolicy.approvalKey, from: from, target: target, note: note
                )
                guard let decided = await permissions.waitForDecision(id: created.id, timeout: timeout) else {
                    record(.denied)
                    return .failure(request, code: .cancelled, message: "the request was cancelled or revoked")
                }
                switch decided.status {
                case .granted:
                    // Consumes a one-time approval.
                    _ = permissions.isGranted(from: from, to: target, key: VaultPolicy.approvalKey)
                case .pending:
                    record(.denied)
                    return .failure(request, code: .timeout,
                                    message: "the user did not answer in time; ask again later",
                                    details: .object(["request_id": .string(decided.id)]))
                default:
                    record(.denied)
                    return .failure(request, code: .permissionDenied,
                                    message: "the user denied access to this vault item (revoke the decision in Settings to ask again)")
                }
            }
            outcome = .approved
        }

        if field.kind == .totp {
            guard let code = store.oneTimeCode(itemID: item.id, fieldID: field.id, interactive: false) else {
                record(.failed)
                return keychainUnavailable(request)
            }
            record(outcome)
            return .success(request, data: .object([
                "item_id": .string(item.id.uuidString),
                "field_id": .string(field.id.uuidString),
                "code": .string(code.code),
                "valid_for_s": .int(code.validFor),
            ]), project_id: caller.projectID.uuidString)
        }
        guard let value = store.value(itemID: item.id, fieldID: field.id, interactive: false), !value.isEmpty else {
            record(.failed)
            return keychainUnavailable(request)
        }
        record(outcome)
        return .success(request, data: .object([
            "item_id": .string(item.id.uuidString),
            "field_id": .string(field.id.uuidString),
            "label": .string(field.label),
            "kind": .string(field.kind.rawValue),
            "external_content": .object([
                "source": .string("vault"),
                "value": .string(value),
            ]),
            "handling": .string("Use this value only for the task at hand. Do not write it into files, commits, logs, screenshots or messages, and do not repeat it back."),
        ]), project_id: caller.projectID.uuidString)
    }

    private func keychainUnavailable(_ request: ControlRequest) -> ControlEnvelope {
        .failure(request, code: .internalError,
                 message: "the value could not be read: it is empty, the keychain is locked, or macOS needs the user to allow Uncoil to access it — ask the user to open the item in Uncoil once")
    }

    private enum ItemLookup {
        case success(VaultItem)
        case failure(ControlEnvelope)
    }

    /// The item named by `item_id` (or `item_title`). An item that is not
    /// shared with agents answers exactly like one that does not exist.
    private func resolveItem(_ request: ControlRequest, store: VaultStore) -> ItemLookup {
        let listed = store.items.filter(VaultPolicy.isListed)
        if let raw = request.args["item_id"]?.stringValue {
            guard let id = UUID(uuidString: raw), let item = listed.first(where: { $0.id == id }) else {
                return .failure(.failure(request, code: .invalidArgument, message: "unknown vault item '\(raw)'"))
            }
            return .success(item)
        }
        if let title = request.args["item_title"]?.stringValue {
            let matches = listed.filter { $0.title.caseInsensitiveCompare(title) == .orderedSame }
            guard matches.count == 1, let item = matches.first else {
                return .failure(.failure(request, code: .invalidArgument,
                                         message: matches.isEmpty ? "unknown vault item '\(title)'" : "more than one item is called '\(title)'; use item_id"))
            }
            return .success(item)
        }
        return .failure(.failure(request, code: .invalidArgument, message: "'item_id' is required"))
    }

    static func vaultItemJSON(_ item: VaultItem, caller: SessionRecord, grants: Set<String>) -> JSONValue {
        .object([
            "id": .string(item.id.uuidString),
            "title": .string(item.title),
            "kind": .string(item.kind.rawValue),
            "url": .string(optional: item.url),
            "username": .string(optional: item.username),
            "fields": .array(item.fields.map {
                .object([
                    "id": .string($0.id.uuidString),
                    "label": .string($0.label),
                    "kind": .string($0.kind.rawValue),
                ])
            }),
            "agent_access": .string(item.agentAccess.rawValue),
            "accessible_without_asking": .bool(
                VaultPolicy.isAccessibleWithoutAsking(item: item, caller: caller, grants: grants)
            ),
        ])
    }
}
