import XCTest
@testable import Uncoil

/// `AttentionSettings` replaces the emphasis + style pair in memory, and both
/// directions of the legacy bridge have to hold: an old file reads into the
/// new model without anyone's choices changing, and the new model writes the
/// nearest old pair so a downgrade keeps them too.
@MainActor
final class AttentionSettingsTests: XCTestCase {
    private func decode(_ json: String) throws -> AttentionSettings {
        try JSONDecoder().decode(AttentionSettings.self, from: Data(json.utf8))
    }

    // MARK: - Legacy decode

    func testTheDefaultIsWhatAnUntouchedLegacyFileDescribes() {
        XCTAssertEqual(AttentionSettings.derived(emphasis: nil, style: nil), .default)
        XCTAssertEqual(AttentionSettings.default.legacyEmphasis, .subtle)
        XCTAssertEqual(AttentionSettings.default.legacyStyle, .default)
    }

    func testLegacyOffHoldsStillAtTheOldSteadyBorder() {
        let settings = AttentionSettings.derived(emphasis: .off, style: nil)
        XCTAssertFalse(settings.animation.enabled)
        XCTAssertEqual(settings.indicator.washOpacity, 0)
        XCTAssertEqual(settings.indicator.borderOpacityLow, 0.55, accuracy: 0.0001)
        XCTAssertEqual(settings.indicator.borderOpacityHigh, 0.55, accuracy: 0.0001)
        XCTAssertEqual(settings.legacyEmphasis, .off)
    }

    func testLegacySubtleKeepsItsSpeedAndStrength() {
        let settings = AttentionSettings.derived(emphasis: .subtle, style: nil)
        XCTAssertTrue(settings.animation.enabled)
        // The legacy period was half a cycle; the new one is a full one.
        XCTAssertEqual(settings.animation.period, 3.6, accuracy: 0.0001)
        XCTAssertEqual(settings.indicator.washOpacity, 0.10, accuracy: 0.0001)
        XCTAssertEqual(settings.indicator.borderOpacityLow, 0.32, accuracy: 0.0001)
        XCTAssertEqual(settings.indicator.borderOpacityHigh, 0.58, accuracy: 0.0001)
        XCTAssertEqual(settings.indicator.kind, .borderAndWash)
    }

    func testLegacyFullIsFasterAndStronger() {
        var style = AttentionStyle()
        style.speed = 2
        style.intensity = 1.5
        let settings = AttentionSettings.derived(emphasis: .full, style: style)
        XCTAssertEqual(settings.animation.period, 0.9, accuracy: 0.0001)
        XCTAssertEqual(settings.indicator.washOpacity, 0.36, accuracy: 0.0001)
        XCTAssertEqual(settings.indicator.borderOpacityHigh, 1, accuracy: 0.0001, "clamped at 1")
        XCTAssertEqual(settings.legacyEmphasis, .full)
    }

    func testLegacySwitchesBecomeRules() {
        var style = AttentionStyle()
        style.markPermission = false
        style.markUnseen = false
        style.inputLooksReady = true
        style.highlightRows = false
        style.animateWorkingOrb = false
        let settings = AttentionSettings.derived(emphasis: .subtle, style: style)
        XCTAssertFalse(settings.rule(.permission).mark)
        XCTAssertFalse(settings.rule(.input).mark, "a finished turn shown as ready was never marked")
        XCTAssertEqual(settings.rule(.input).orb, .calm)
        for trigger in [AttentionTrigger.turnDone, .backgroundWait, .problem, .unread] {
            XCTAssertFalse(settings.rule(trigger).mark, "\(trigger) followed markUnseen")
        }
        XCTAssertFalse(settings.scope.sidebarRows.color)
        XCTAssertFalse(settings.animation.animateWorkingOrb)
    }

    // MARK: - Projection round trip

    /// Whatever an old build wrote comes back out unchanged, so saving from the
    /// new build and downgrading again shows the user what they had.
    func testLegacyPairSurvivesTheNewModel() {
        let emphases: [AttentionEmphasis] = [.off, .subtle, .full]
        let speeds = [0.5, 1.0, 1.3, 2.0]
        let intensities = [0.4, 1.0, 1.2, 1.6]
        for emphasis in emphases {
            for speed in speeds {
                for intensity in intensities {
                    var style = AttentionStyle()
                    style.speed = speed
                    style.intensity = intensity
                    style.markInput = false
                    style.pulseWaitingOrb = false
                    let settings = AttentionSettings.derived(emphasis: emphasis, style: style)
                    XCTAssertEqual(settings.legacyEmphasis, emphasis, "\(emphasis) \(speed) \(intensity)")
                    XCTAssertEqual(settings.legacyStyle, style, "\(emphasis) \(speed) \(intensity)")
                }
            }
        }
    }

    func testNewOnlySettingsSurviveALegacyEdit() {
        var settings = AttentionSettings.default
        settings.indicator.kind = .leadingBar
        settings.acknowledge.viewDwell = 2
        settings.update(.subagentWait) { $0.mark = true }
        // An older build turned the pulse off and saved its keys.
        let loaded = SettingsStore.loadAttention(settings, emphasis: .off, style: settings.legacyStyle)
        XCTAssertFalse(loaded.animation.enabled, "the older build's change is applied")
        XCTAssertEqual(loaded.acknowledge.viewDwell, 2, "and nothing it could not express is lost")
        XCTAssertTrue(loaded.rule(.subagentWait).mark)
    }

    func testMatchingLegacyKeysLeaveTheModelAlone() {
        var settings = AttentionSettings.default
        settings.indicator.kind = .dot
        let loaded = SettingsStore.loadAttention(
            settings, emphasis: settings.legacyEmphasis, style: settings.legacyStyle
        )
        XCTAssertEqual(loaded.indicator.kind, .dot)
        XCTAssertEqual(loaded, settings)
    }

    // MARK: - Decoding

    func testFullRoundTrip() throws {
        var settings = AttentionSettings.default
        settings.indicator.kind = .glow
        settings.indicator.glowRadius = 6
        settings.animation.curve = .step
        settings.animation.period = 1.2
        settings.animation.stopAfter = .cycles(7)
        settings.animation.maxSimultaneous = 3
        settings.acknowledge.mode = .onReply
        settings.scope.statusOrb.motion = false
        settings.markDirectedSessions = true
        settings.update(.problem) {
            $0.color = .custom(0x12AB34)
            $0.indicator = .leadingBar
            $0.priority = 95
        }
        settings.update(.input) { $0.color = .token(.warn) }
        let data = try JSONEncoder().encode(settings)
        XCTAssertEqual(try JSONDecoder().decode(AttentionSettings.self, from: data), settings)
    }

    func testUnknownEnumValuesFallBackInsteadOfFailing() throws {
        let settings = try decode("""
        {"indicator":{"kind":"sparkle","borderWidth":2},
         "animation":{"curve":"bounce","period":2,"stopAfter":"forever"},
         "rules":{"input":{"mark":false,"orb":"rainbow","indicator":"laser","color":"plaid"},
                  "telepathy":{"mark":true}},
         "acknowledge":{"mode":"telepathically"}}
        """)
        XCTAssertEqual(settings.indicator.kind, .borderAndWash)
        XCTAssertEqual(settings.indicator.borderWidth, 2)
        XCTAssertEqual(settings.animation.curve, .easeInOut)
        XCTAssertEqual(settings.animation.period, 2)
        XCTAssertEqual(settings.animation.stopAfter, .never)
        XCTAssertFalse(settings.rule(.input).mark, "known fields of the rule still load")
        XCTAssertEqual(settings.rule(.input).orb, .status)
        XCTAssertNil(settings.rule(.input).indicator, "an unknown indicator follows the global one")
        XCTAssertEqual(settings.rule(.input).color, .status)
        XCTAssertEqual(settings.acknowledge.mode, .onView)
        XCTAssertEqual(settings.rule(.permission), .default(for: .permission))
    }

    func testOutOfRangeNumbersAreClamped() throws {
        let settings = try decode("""
        {"indicator":{"borderWidth":40,"washOpacity":3,"borderOpacityLow":0.9,"borderOpacityHigh":0.2,
                      "barWidth":0,"dotSize":99,"glowRadius":-4,"cornerRadius":500},
         "animation":{"period":0.01,"maxSimultaneous":-3,"stopAfter":"cycles:100000"},
         "acknowledge":{"viewDwell":60},
         "rules":{"permission":{"priority":1000}}}
        """)
        XCTAssertEqual(settings.indicator.borderWidth, 3)
        XCTAssertEqual(settings.indicator.washOpacity, 0.4)
        XCTAssertEqual(settings.indicator.borderOpacityHigh, 0.9, "high never sits below low")
        XCTAssertEqual(settings.indicator.barWidth, 2)
        XCTAssertEqual(settings.indicator.dotSize, 10)
        XCTAssertEqual(settings.indicator.glowRadius, 1)
        XCTAssertEqual(settings.indicator.cornerRadius, 12)
        XCTAssertEqual(settings.animation.period, 0.4, "never faster than the floor")
        XCTAssertEqual(settings.animation.maxSimultaneous, 0)
        XCTAssertEqual(settings.animation.stopAfter, .cycles(100))
        XCTAssertEqual(settings.acknowledge.viewDwell, 5)
        XCTAssertEqual(settings.rule(.permission).priority, 100)
    }

    func testAnEmptyObjectIsTheDefault() throws {
        XCTAssertEqual(try decode("{}"), .default)
    }

    func testColoursEncodeAsReadableStrings() throws {
        XCTAssertEqual(AttentionColor.custom(0xABCDEF).encoded, "#ABCDEF")
        XCTAssertEqual(AttentionColor(encoded: "#abcdef"), .custom(0xABCDEF))
        XCTAssertEqual(AttentionColor(encoded: "token:danger"), .token(.danger))
        XCTAssertEqual(AttentionColor(encoded: "#12"), .status)
    }

    // MARK: - Modes

    func testPermissionOnlyLeavesOnlyPermissionMarked() {
        var settings = AttentionSettings.default
        XCTAssertFalse(settings.isPermissionOnly)
        settings.applyPermissionOnly()
        XCTAssertTrue(settings.isPermissionOnly)
        XCTAssertTrue(settings.rule(.permission).mark)
        for trigger in AttentionTrigger.allCases where trigger != .permission {
            XCTAssertFalse(settings.rule(trigger).mark, "\(trigger)")
        }
    }

    // MARK: - Store

    func testTheStorePersistsBothTheModelAndItsLegacyProjection() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("UncoilAttentionSettings-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = SettingsStore(directory: dir)
        store.updateAttention {
            $0.animation.enabled = false
            $0.indicator.kind = .leadingBar
        }
        XCTAssertEqual(AttentionMotion.shared.settings.indicator.kind, .leadingBar)

        let json = try XCTUnwrap(JSONSerialization.jsonObject(
            with: Data(contentsOf: dir.appendingPathComponent("settings.json"))
        ) as? [String: Any])
        XCTAssertNotNil(json["attention"])
        XCTAssertEqual(json["attentionEmphasis"] as? String, "off", "an older build reads the pulse as off")

        let reloaded = SettingsStore(directory: dir)
        XCTAssertEqual(reloaded.attention.indicator.kind, .leadingBar)
        XCTAssertEqual(reloaded.attentionEmphasis, .off)

        reloaded.resetAttention()
        let reset = try XCTUnwrap(JSONSerialization.jsonObject(
            with: Data(contentsOf: dir.appendingPathComponent("settings.json"))
        ) as? [String: Any])
        XCTAssertNil(reset["attention"])
        XCTAssertNil(reset["attentionEmphasis"])
        _ = SettingsStore(directory: FileManager.default.temporaryDirectory
            .appendingPathComponent("UncoilAttentionSettingsReset-\(UUID().uuidString)"))
    }
}
