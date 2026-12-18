//  TakeawayTemplatesTests.swift
//  kJLogTests — @agent-vision, Sprint 2
//
//  Pure-logic tests for the Takeaway Deconstructor and the Plate Clarifier gate.
//  kJ only.

import XCTest
@testable import kJLog

final class TakeawayTemplatesTests: XCTestCase {

    /// A charcoal chicken with user-entered values.
    private func filledChicken() -> TakeawayTemplate {
        var t = TakeawayTemplates.charcoalChicken
        t.defaultKJ = 2_400
        t.chips = t.chips.map { chip in
            var c = chip
            switch chip.key {
            case "skin": c.kJMagnitude = 650
            case "sauce": c.kJMagnitude = 300
            case "pickles-slaw": c.kJMagnitude = 120
            case "large-piece": c.kJMagnitude = 1_100
            default: break
            }
            return c
        }
        return t
    }

    // MARK: Catalog (rule 2: no invented numbers)

    func testCatalogShipsNoKJValues() {
        for template in TakeawayTemplates.all {
            XCTAssertNil(template.defaultKJ, template.name)
            XCTAssertTrue(template.chips.allSatisfy { $0.kJMagnitude == nil }, template.name)
            XCTAssertTrue(template.needsValue)
        }
    }

    func testPreWiredChipLabels() {
        XCTAssertEqual(ModifierChips.all.map(\.label),
                       ["- Bun", "- Rice/Vermicelli", "- Skin", "- Sauce", "+ Pickles/Slaw", "+ 1 Large Piece"])
    }

    func testTemplateIDsAreUnique() {
        XCTAssertEqual(Set(TakeawayTemplates.all.map(\.id)).count, TakeawayTemplates.all.count)
    }

    // MARK: Maths

    func testNoChipsGivesBase() throws {
        let r = try TakeawayMath.result(for: filledChicken(), selection: TakeawaySelection())
        XCTAssertEqual(r.totalKJ, 2_400)
        XCTAssertTrue(r.appliedTags.isEmpty)
    }

    func testDeductionsAndAdditionsApplyWithSignsInTemplateOrder() throws {
        // Toggled in reverse order; tags must still come out in template order.
        let sel = TakeawaySelection().applying("pickles-slaw").applying("sauce").applying("skin")
        let r = try TakeawayMath.result(for: filledChicken(), selection: sel)
        XCTAssertEqual(r.totalKJ, 2_400 - 650 - 300 + 120)
        XCTAssertEqual(r.appliedTags, [
            ModifierTag(label: "- Skin", kJDelta: -650),
            ModifierTag(label: "- Sauce", kJDelta: -300),
            ModifierTag(label: "+ Pickles/Slaw", kJDelta: 120),
        ])
    }

    func testToggleTwiceRestoresTotalAndNeverMutatesTemplate() throws {
        let template = filledChicken()
        let before = template
        let on = TakeawaySelection().toggling("skin")
        let off = on.toggling("skin")
        XCTAssertEqual(try TakeawayMath.result(for: template, selection: on).totalKJ, 1_750)
        XCTAssertEqual(try TakeawayMath.result(for: template, selection: off).totalKJ, 2_400)
        XCTAssertEqual(template, before)
    }

    func testUnapplyIsInverseOfApply() throws {
        let tags = [ModifierTag(label: "- Skin", kJDelta: -650), ModifierTag(label: "+ 1 Large Piece", kJDelta: 1_100)]
        let applied = try TakeawayMath.total(defaultKJ: 2_400, applying: tags)
        XCTAssertEqual(applied, 2_850)
        XCTAssertEqual(try TakeawayMath.total(applied, unapplying: tags), 2_400)
    }

    func testMissingBaseThrows() {
        XCTAssertThrowsError(try TakeawayMath.result(for: TakeawayTemplates.burger, selection: .init())) {
            XCTAssertEqual($0 as? TakeawayMathError, .missingDefaultKJ)
        }
    }

    func testSelectingChipWithoutValueThrows() {
        var t = TakeawayTemplates.burger
        t.defaultKJ = 2_000
        XCTAssertThrowsError(try TakeawayMath.result(for: t, selection: TakeawaySelection().applying("bun"))) {
            XCTAssertEqual($0 as? TakeawayMathError, .missingChipValue(label: "- Bun"))
        }
    }

    func testUnknownChipThrows() {
        XCTAssertThrowsError(try TakeawayMath.result(for: filledChicken(), selection: TakeawaySelection().applying("bun"))) {
            XCTAssertEqual($0 as? TakeawayMathError, .unknownChip(key: "bun"))
        }
    }

    func testDeductionsBeyondBaseThrowRatherThanClampToZero() {
        var t = filledChicken()
        t.defaultKJ = 500
        XCTAssertThrowsError(try TakeawayMath.result(for: t, selection: TakeawaySelection().applying("skin"))) {
            guard case .deductionsExceedBase = $0 as? TakeawayMathError else { return XCTFail("\($0)") }
        }
    }

    func testDeductionsExactlyCancellingBaseGiveZero() throws {
        XCTAssertEqual(try TakeawayMath.total(defaultKJ: 0.3, applying: [
            ModifierTag(label: "a", kJDelta: -0.1), ModifierTag(label: "b", kJDelta: -0.2),
        ]), 0)
    }

    func testNonFiniteInputsThrow() {
        var t = filledChicken()
        t.defaultKJ = .nan
        XCTAssertThrowsError(try TakeawayMath.result(for: t, selection: .init()))
        t = filledChicken()
        t.chips[0].kJMagnitude = .infinity
        XCTAssertThrowsError(try TakeawayMath.result(for: t, selection: TakeawaySelection().applying(t.chips[0].key)))
        XCTAssertThrowsError(try TakeawayMath.total(defaultKJ: -1, applying: []))
    }

    // MARK: Preset bridge

    func testPresetRoundTripKeepsValuesAndLocksOverride() {
        let template = filledChicken()
        let preset = TakeawayTemplates.makePreset(for: template)
        XCTAssertEqual(preset.id, template.id)
        XCTAssertEqual(preset.category, TakeawayTemplates.presetCategory)
        XCTAssertEqual(preset.kJPerUnit, 2_400)
        XCTAssertTrue(preset.isOverrideLocked)
        XCTAssertEqual(preset.modifierTags.first, ModifierTag(label: "- Skin", kJDelta: -650))

        let merged = TakeawayTemplates.merged(TakeawayTemplates.charcoalChicken, with: preset)
        XCTAssertEqual(merged, template)
    }

    func testMergeIgnoresTagWithWrongSign() {
        let preset = TakeawayTemplates.makePreset(for: TakeawayTemplates.burger)
        preset.kJPerUnit = 2_000
        preset.modifierTags = [ModifierTag(label: "- Bun", kJDelta: 500)]  // a deduction stored as positive
        let merged = TakeawayTemplates.merged(TakeawayTemplates.burger, with: preset)
        XCTAssertEqual(merged.defaultKJ, 2_000)
        XCTAssertNil(merged.chip("bun")?.kJMagnitude)
    }

    func testPartialEntryStoresOnlyValuedChips() {
        var t = TakeawayTemplates.burger
        t.defaultKJ = 2_000
        t.chips[0].kJMagnitude = 700  // - Bun
        let preset = TakeawayTemplates.makePreset(for: t)
        XCTAssertEqual(preset.modifierTags, [ModifierTag(label: "- Bun", kJDelta: -700)])
    }

    // MARK: Clarifier

    func testClarifierQuestionsAreOrderedAndDeduplicated() {
        let qs = ClarifierCatalog.questions(for: [.weightBasis, .bacon, .weightBasis])
        XCTAssertEqual(qs.map(\.context), [.bacon, .weightBasis])
        XCTAssertEqual(ClarifierCatalog.bacon.options.map(\.label), ["Round middle bacon", "Streaky"])
        XCTAssertEqual(ClarifierCatalog.egg.options.map(\.label), ["Egg white only", "Whole fried"])
        XCTAssertEqual(ClarifierCatalog.weightBasis.options.map(\.label), ["Frozen weight", "Cooked weight"])
    }

    // MARK: Cloud Vision consent (rule 5, Guideline 5.1.2)

    private func freshDefaults() -> UserDefaults {
        let name = "kJLogTests.consent.\(UUID().uuidString)"
        let d = UserDefaults(suiteName: name)!
        d.removePersistentDomain(forName: name)
        return d
    }

    func testCloudVisionConsentDefaultsToOff() {
        let d = freshDefaults()
        XCTAssertFalse(CloudVisionConsent.isGranted(in: d))
        XCTAssertNil(CloudVisionConsent.grant(in: d))
        XCTAssertFalse(PlateClarification().cloudAssistRequested)
    }

    func testConsentGrantAndRevoke() {
        let d = freshDefaults()
        CloudVisionConsent.recordGrant(in: d)
        XCTAssertNotNil(CloudVisionConsent.grant(in: d))
        CloudVisionConsent.revoke(in: d)
        XCTAssertNil(CloudVisionConsent.grant(in: d))
    }

    func testConsentFromOlderDisclosureVersionDoesNotCount() {
        let d = freshDefaults()
        d.set(CloudVisionConsent.version - 1, forKey: CloudVisionConsent.defaultsKey)
        XCTAssertFalse(CloudVisionConsent.isGranted(in: d))
    }

    func testStubNeverReturnsData() async {
        let d = freshDefaults()
        CloudVisionConsent.recordGrant(in: d)
        let grant = CloudVisionConsent.grant(in: d)!
        do {
            _ = try await CloudVisionAssistStub().analyze(photo: Data([0xFF]), consent: grant)
            XCTFail("Stub must not succeed")
        } catch {
            XCTAssertEqual(error as? CloudVisionAssistError, .notAvailable)
        }
    }
}
