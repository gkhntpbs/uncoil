import XCTest
@testable import Uncoil

final class VaultPolicyTests: XCTestCase {
    private let projectID = UUID()
    private lazy var caller = SessionRecord(projectID: projectID, provider: .claude, accountID: nil, title: "claude")
    private let readGrants: Set<String> = ["vault.list", "vault.read"]

    private func item(_ access: VaultItem.AgentAccess, allowed: [UUID] = []) -> VaultItem {
        VaultItem(title: "x", fields: [VaultField(label: "p", kind: .password)],
                  agentAccess: access, allowedSessionIDs: allowed)
    }

    private func decide(_ item: VaultItem, grants: Set<String>? = nil, project: UUID? = nil) -> VaultPolicy.Decision {
        VaultPolicy.authorizeRead(item: item, itemProjectID: project ?? projectID, caller: caller, grants: grants ?? readGrants)
    }

    func testEachPolicy() {
        XCTAssertEqual(decide(item(.never)), .deny(.permissionDenied, "this item is not shared with agents"))
        XCTAssertEqual(decide(item(.ask)), .ask)
        XCTAssertEqual(decide(item(.projectSessions)), .allow)
        XCTAssertEqual(decide(item(.specificSessions, allowed: [caller.id])), .allow)
        XCTAssertEqual(decide(item(.specificSessions, allowed: [UUID()])), .ask,
                       "a session not on the list asks rather than being refused")
    }

    func testTheGrantComesFirst() {
        for access in VaultItem.AgentAccess.allCases {
            guard case .deny(let code, _) = decide(item(access), grants: ["vault.list"]) else {
                return XCTFail("\(access) without vault.read must be refused")
            }
            XCTAssertEqual(code, .capabilityDisabled)
        }
    }

    func testAnotherProjectsItemIsNeverReadable() {
        guard case .deny(let code, _) = decide(item(.projectSessions), project: UUID()) else {
            return XCTFail("cross-project read must be refused")
        }
        XCTAssertEqual(code, .permissionDenied)
    }

    func testNeverItemsAreNotListed() {
        XCTAssertFalse(VaultPolicy.isListed(item(.never)))
        XCTAssertTrue(VaultPolicy.isListed(item(.ask)))
    }

    func testVaultGrantsAreOptIn() {
        XCTAssertFalse(PolicyEngine.defaultGrants.contains("vault.list"))
        XCTAssertFalse(PolicyEngine.defaultGrants.contains("vault.read"))
        XCTAssertTrue(PolicyEngine.optionalGrants.isSuperset(of: ["vault.list", "vault.read"]))
        XCTAssertFalse(SessionPreset.builtInDefaults.contains { preset in
            preset.grantedCapabilities.contains { $0.hasPrefix("vault.") }
        }, "no built-in preset hands out the vault")
    }
}
