import Foundation
import Testing
@testable import FlipCore

@Suite struct ListingDraftTests {
    func generator(sale: Decimal = 56, buy: Decimal = 12, options: ListingOptions = .init(), _ change: (inout Valuation) -> Void = { _ in }) throws -> ListingDraftGenerator {
        var v = try sample()
        change(&v)
        return ListingDraftGenerator(valuation: v, margin: .init(buyPrice: buy, salePrice: sale, fees: FeeSchedule()), minimumProfit: 25, options: options)
    }

    @Test func ebayTitleLeadsWithBrandAndRepeatsNothing() throws {
        #expect(try generator().ebayTitle == "Country Road wool blazer Size AU 12 Navy tailored work")
    }

    @Test func ebayTitleNeverExceedsTheLimitOrCutsAWord() throws {
        let title = try generator {
            $0.item.title = "Extraordinarily long descriptive vintage handmade embroidered ceremonial jacket"
            $0.item.keywords = ["bohemian", "festival", "collectable"]
        }.ebayTitle
        #expect(title.count <= 80)
        #expect(title.hasPrefix("Country Road Extraordinarily"))
        let known = Set("Country Road Extraordinarily long descriptive vintage handmade embroidered ceremonial jacket Size AU 12 Navy Wool bohemian festival collectable".split(separator: " "))
        #expect(title.split(separator: " ").allSatisfy(known.contains))
        #expect(!title.hasSuffix("Size"))
    }

    @Test func descriptionDisclosesFlawsAndLeavesMeasurementsToFill() throws {
        let draft = try generator().draft(for: .ebay)
        #expect(draft.body.contains("Light pilling at cuffs"))
        #expect(draft.body.contains("Pit to pit: [__ cm]"))
        #expect(draft.body.contains("Australia Post"))
        #expect(draft.specifics.contains(.init(name: "Colour", value: "Navy")))
        #expect(!draft.specifics.contains { $0.name == "Model" })
        #expect(try generator { $0.item.flaws = [] }.draft(for: .ebay).body.contains("[Check the item over"))
    }

    @Test func htmlIsEscaped() throws {
        let html = try #require(generator { $0.item.title = "Salt & <b>pepper</b>" }.draft(for: .ebay).html)
        #expect(html.contains("Salt &amp; &lt;b&gt;pepper"))
    }

    @Test func pricesLeaveRoomToHaggleAboveTheTargetProfit() throws {
        let (price, floor) = try generator().pricing
        #expect(price == d("61.95"))
        #expect(floor == 48)            // 85% of 56, rounded up
        let tight = try generator(buy: 30).pricing
        #expect(tight.floor == 55)      // 30 + 25 beats 85%
        let hopeless = try generator(sale: 10).pricing
        #expect(hopeless.price >= hopeless.floor && hopeless.floor == 9)
    }

    @Test func facebookDraftFollowsTheOptions() throws {
        let open = try generator().draft(for: .facebook)
        #expect(open.title == "Country Road wool blazer, size AU 12")
        #expect(open.body.contains("[suburb]") && open.body.contains("No holds") && open.body.contains("PayID"))
        let set = try generator(options: .init(suburb: "Footscray", noHolds: false, acceptsPayID: false)).draft(for: .facebook)
        #expect(set.body.contains("Pickup from Footscray") && !set.body.contains("holds") && !set.body.contains("PayID"))
        #expect(try generator { $0.suggestedParcel = .pickupOnly }.draft(for: .facebook).body.contains("Can post") == false)
    }
}
