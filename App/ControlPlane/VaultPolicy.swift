import Foundation

/// Who may read a vault item, as a pure function of the item, the caller and
/// the caller's grants — so the whole matrix is testable without a socket.
enum VaultPolicy {
    static let listGrant = "vault.list"
    static let readGrant = "vault.read"
    /// The per-target permission key an `ask` read is approved under.
    static let approvalKey = "vault.read_item"

    enum Decision: Equatable {
        case allow
        /// Allowed once the user approves this caller for this item.
        case ask
        case deny(ControlErrorCode, String)
    }

    /// The permission target an approval is recorded under: per item, so a
    /// permanent approval covers the item's fields together.
    static func approvalTarget(itemID: UUID) -> String {
        "vault:\(itemID.uuidString)"
    }

    /// Whether an agent is told the item exists at all.
    static func isListed(_ item: VaultItem) -> Bool {
        item.agentAccess != .never
    }

    static func authorizeRead(
        item: VaultItem,
        itemProjectID: UUID,
        caller: SessionRecord,
        grants: Set<String>
    ) -> Decision {
        guard grants.contains(readGrant) else {
            return .deny(.capabilityDisabled, "\(readGrant) is not granted to this session")
        }
        guard caller.projectID == itemProjectID else {
            return .deny(.permissionDenied, "vault items are readable only by sessions of their own project")
        }
        switch item.agentAccess {
        case .never:
            return .deny(.permissionDenied, "this item is not shared with agents")
        case .ask:
            return .ask
        case .projectSessions:
            return .allow
        case .specificSessions:
            return item.allowedSessionIDs.contains(caller.id) ? .allow : .ask
        }
    }

    /// What `list` tells the caller about an item without asking anyone.
    static func isAccessibleWithoutAsking(item: VaultItem, caller: SessionRecord, grants: Set<String>) -> Bool {
        authorizeRead(item: item, itemProjectID: caller.projectID, caller: caller, grants: grants) == .allow
    }
}
