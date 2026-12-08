import AppKit
import XCTest
@testable import Uncoil

@MainActor
final class VaultStoreTests: XCTestCase {
    private var directory: URL!
    private var backend: InMemoryVaultBackend!
    private let projectID = UUID()
    private let secret = "hunter2-very-secret"

    override func setUp() async throws {
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("vault-tests-\(UUID().uuidString)", isDirectory: true)
        backend = InMemoryVaultBackend()
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: directory)
    }

    private func makeStore() -> VaultStore {
        VaultStore(projectID: projectID, dataDirectory: directory, backend: backend)
    }

    private func addLogin(to store: VaultStore) -> (VaultItem, VaultField) {
        let password = VaultField(label: "Password", kind: .password)
        let item = VaultItem(
            title: "Staging admin", kind: .login, url: "https://staging.example.com",
            username: "qa-admin", fields: [password], agentAccess: .ask
        )
        store.add(item, values: [password.id: secret])
        return (item, password)
    }

    func testMetadataOnDiskNeverContainsAValue() throws {
        let store = makeStore()
        let (item, password) = addLogin(to: store)
        store.recordAgentRead(itemID: item.id, fieldID: password.id, sessionID: UUID(),
                              sessionTitle: "claude", action: "get", outcome: .allowed)

        let items = try String(contentsOf: store.itemsURL, encoding: .utf8)
        let reads = try String(contentsOf: store.readsURL, encoding: .utf8)
        XCTAssertFalse(items.contains(secret))
        XCTAssertFalse(reads.contains(secret))
        XCTAssertTrue(items.contains("qa-admin"), "non-secret metadata is stored")
        XCTAssertEqual(store.value(itemID: item.id, fieldID: password.id, interactive: false), secret)
    }

    func testItemsAndReadsSurviveAReload() {
        let store = makeStore()
        let (item, password) = addLogin(to: store)
        store.recordAgentRead(itemID: item.id, fieldID: password.id, sessionID: nil,
                              sessionTitle: nil, action: "get", outcome: .denied)
        let reloaded = makeStore()
        XCTAssertEqual(reloaded.items.map(\.id), [item.id])
        XCTAssertEqual(reloaded.reads(for: item.id).map(\.outcome), [.denied])
        XCTAssertNil(reloaded.item(id: item.id)?.lastAgentReadAt, "a denied read is not a read")
    }

    func testAnAllowedReadStampsTheItem() {
        let store = makeStore()
        let (item, password) = addLogin(to: store)
        let when = Date(timeIntervalSince1970: 1_800_000_000)
        store.recordAgentRead(itemID: item.id, fieldID: password.id, sessionID: nil,
                              sessionTitle: nil, action: "get", outcome: .approved, at: when)
        XCTAssertEqual(store.item(id: item.id)?.lastAgentReadAt, when)
    }

    func testDeletingAnItemDeletesItsValues() {
        let store = makeStore()
        let (item, _) = addLogin(to: store)
        XCTAssertEqual(backend.values.count, 1)
        store.delete(id: item.id)
        XCTAssertTrue(backend.values.isEmpty)
        XCTAssertTrue(makeStore().items.isEmpty)
    }

    func testRemovingAFieldDeletesItsValue() {
        let store = makeStore()
        var (item, _) = addLogin(to: store)
        item.fields = []
        store.update(item)
        XCTAssertTrue(backend.values.isEmpty)
    }

    func testDeleteEverythingLeavesNothing() {
        let store = makeStore()
        _ = addLogin(to: store)
        store.deleteEverything()
        XCTAssertTrue(backend.values.isEmpty)
        XCTAssertFalse(FileManager.default.fileExists(atPath: store.directory.path))
    }

    func testALockedKeychainIsANilAnswerNotAHang() {
        let store = makeStore()
        let (item, password) = addLogin(to: store)
        backend.isLocked = true
        XCTAssertNil(store.value(itemID: item.id, fieldID: password.id, interactive: false))
    }

    func testOneTimeCodesNeverExposeTheSeed() {
        let store = makeStore()
        let totp = VaultField(label: "2FA", kind: .totp)
        let item = VaultItem(title: "Admin 2FA", fields: [totp])
        // RFC 6238's SHA1 test key, base32.
        store.add(item, values: [totp.id: "GEZDGNBVGY3TQOJQGEZDGNBVGY3TQOJQ"])
        let code = store.oneTimeCode(itemID: item.id, fieldID: totp.id, interactive: false,
                                     at: Date(timeIntervalSince1970: 59))
        XCTAssertEqual(code?.code, "287082")
        XCTAssertEqual(code?.validFor, 1)
    }

    func testFieldsResolveByIdOrLabel() {
        let field = VaultField(label: "Password", kind: .password)
        let item = VaultItem(title: "x", fields: [field])
        XCTAssertEqual(item.field(idOrLabel: field.id.uuidString), field)
        XCTAssertEqual(item.field(idOrLabel: "password"), field)
        XCTAssertNil(item.field(idOrLabel: "token"))
    }
}

final class TOTPTests: XCTestCase {
    // RFC 6238 appendix B, 8-digit codes.
    private let sha1 = Data("12345678901234567890".utf8)
    private let sha256 = Data("12345678901234567890123456789012".utf8)

    func testRFC6238Vectors() {
        let one = TOTP.Parameters(secret: sha1, algorithm: .sha1, digits: 8)
        XCTAssertEqual(TOTP.code(one, at: Date(timeIntervalSince1970: 59)).code, "94287082")
        XCTAssertEqual(TOTP.code(one, at: Date(timeIntervalSince1970: 1_111_111_109)).code, "07081804")
        let two = TOTP.Parameters(secret: sha256, algorithm: .sha256, digits: 8)
        XCTAssertEqual(TOTP.code(two, at: Date(timeIntervalSince1970: 59)).code, "46119246")
        XCTAssertEqual(TOTP.code(two, at: Date(timeIntervalSince1970: 1_111_111_109)).code, "68084774")
    }

    func testBase32IsForgiving() {
        XCTAssertEqual(TOTP.base32Decode("gezd gnbv-gy3t qojq"), Data("1234567890".utf8))
        XCTAssertNil(TOTP.base32Decode("not base32!"))
        XCTAssertNil(TOTP.base32Decode(""))
    }

    func testOtpauthURIsAreRead() {
        let uri = "otpauth://totp/Acme:qa?secret=GEZDGNBVGY3TQOJQGEZDGNBVGY3TQOJQ&algorithm=SHA256&digits=8&period=60"
        let parameters = TOTP.parameters(from: uri)
        XCTAssertEqual(parameters?.secret, sha1)
        XCTAssertEqual(parameters?.algorithm, .sha256)
        XCTAssertEqual(parameters?.digits, 8)
        XCTAssertEqual(parameters?.period, 60)
        XCTAssertNil(TOTP.parameters(from: "otpauth://hotp/x?secret=GEZDGNBV"))
    }
}

@MainActor
final class ClipboardGuardTests: XCTestCase {
    private final class FakePasteboard: GuardedPasteboard {
        var changeCount = 0
        var strings: [NSPasteboard.PasteboardType: String] = [:]
        var data: [NSPasteboard.PasteboardType: Data] = [:]

        func clearContents() -> Int {
            changeCount += 1
            strings = [:]
            data = [:]
            return changeCount
        }
        func setString(_ string: String, forType type: NSPasteboard.PasteboardType) -> Bool {
            strings[type] = string
            return true
        }
        func setData(_ value: Data?, forType type: NSPasteboard.PasteboardType) -> Bool {
            data[type] = value
            return true
        }
    }

    func testTheCopyIsConcealedAndClearedWhenUntouched() {
        let board = FakePasteboard()
        let guardian = ClipboardGuard(pasteboard: board)
        let stamp = guardian.copy("s3cret", clearAfter: .seconds(3600))
        XCTAssertEqual(board.strings[.string], "s3cret")
        XCTAssertNotNil(board.data[ClipboardGuard.concealedType])
        XCTAssertTrue(guardian.clearIfUnchanged(since: stamp))
        XCTAssertNil(board.strings[.string])
    }

    func testSomethingCopiedSinceIsLeftAlone() {
        let board = FakePasteboard()
        let guardian = ClipboardGuard(pasteboard: board)
        let stamp = guardian.copy("s3cret", clearAfter: .seconds(3600))
        _ = board.clearContents()
        _ = board.setString("the user's own copy", forType: .string)
        XCTAssertFalse(guardian.clearIfUnchanged(since: stamp))
        XCTAssertEqual(board.strings[.string], "the user's own copy")
    }
}
