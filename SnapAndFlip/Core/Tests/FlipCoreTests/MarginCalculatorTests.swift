import Foundation
import Testing
@testable import FlipCore

/// Decimal literals go through Double, so tests write money as strings.
func d(_ s: String) -> Decimal { Decimal(string: s)! }

let ebayPro = FeeSchedule(percent: d("13.4"), fixed: d("0.30"))

@Suite struct MarginCalculatorTests {
    @Test func followsTheProfitFormula() {
        var fees = ebayPro
        fees.adPercent = 5
        let m = MarginCalculator(buyPrice: 10, salePrice: 60, fees: fees, shippingCost: d("12.05"), packaging: d("1.50"))
        #expect(m.platformFee == d("8.34"))     // 60 x 13.4% + 0.30
        #expect(m.adFee == 3)
        #expect(m.netProfit == d("25.11"))      // 60 - 10 - 8.34 - 3 - 12.05 - 1.50
        #expect(AUD.round(m.netMarginPercent!) == d("41.85"))
        #expect(AUD.round(m.roiPercent!) == d("251.10"))
    }

    @Test func freeItemHasNoROIButStillProfits() {
        let m = MarginCalculator(buyPrice: 0, salePrice: 50, fees: FeeSchedule())
        #expect(m.roiPercent == nil)
        #expect(m.netProfit == 50)
        #expect(m.verdict(DecisionRules()) == .buy)
    }

    @Test func zeroSalePriceNeedsAPriceAndIsNotCharged() {
        let m = MarginCalculator(buyPrice: 5, salePrice: 0, fees: ebayPro)
        #expect(m.netMarginPercent == nil)
        #expect(m.platformFee == 0)
        #expect(m.verdict(DecisionRules()) == .needsPrice)
        #expect(m.maxBuyPrice(DecisionRules()) == nil)
    }

    @Test func buyerPaidPostageCostsNothingButIsStillInTheFeeBase() {
        let m = MarginCalculator(buyPrice: 10, salePrice: 60, fees: ebayPro, shippingCost: 20, buyerPaysShipping: true)
        #expect(m.shippingNet == 0)
        #expect(m.feeBase == 80)
        #expect(m.platformFee == d("11.02"))    // 80 x 13.4% + 0.30
        #expect(m.netProfit == d("38.98"))
        var itemOnly = m
        itemOnly.fees.appliesToPostage = false
        #expect(itemOnly.platformFee == d("8.34"))
    }

    @Test func gstIsAddedOnlyWhenTheRateExcludesIt() {
        var fees = FeeSchedule(percent: 10, fixed: d("0.30"), adPercent: 2)
        #expect(MarginCalculator(buyPrice: 0, salePrice: 100, fees: fees).platformFee == d("10.30"))
        fees.includesGST = false
        let m = MarginCalculator(buyPrice: 0, salePrice: 100, fees: fees)
        #expect(m.platformFee == d("11.33"))
        #expect(m.adFee == d("2.20"))
    }

    @Test(arguments: [("0.05", "0.01"), ("0.03", "0.00"), ("33.33", "3.33"), ("33.35", "3.34")])
    func feesRoundHalfUpToTheCent(sale: String, fee: String) {
        #expect(MarginCalculator(buyPrice: 0, salePrice: d(sale), fees: FeeSchedule(percent: 10)).platformFee == d(fee))
    }

    @Test func decimalStaysExact() {
        let m = MarginCalculator(buyPrice: d("0.10"), salePrice: d("0.30"), fees: FeeSchedule(), packaging: d("0.20"))
        #expect(m.netProfit == 0)
    }

    @Test func maxBuyMeetsBothTargets() throws {
        // Cheap: the $25 minimum binds. Dear: the 100% ROI binds.
        #expect(MarginCalculator(buyPrice: 0, salePrice: 40, fees: FeeSchedule()).maxBuyPrice(DecisionRules()) == 15)
        #expect(MarginCalculator(buyPrice: 0, salePrice: 200, fees: FeeSchedule()).maxBuyPrice(DecisionRules()) == 100)
        #expect(MarginCalculator(buyPrice: 0, salePrice: 20, fees: FeeSchedule()).maxBuyPrice(DecisionRules()) == nil)

        // Paying the maximum really does meet both; a cent more doesn't.
        var m = MarginCalculator(buyPrice: 0, salePrice: d("87.35"), fees: ebayPro, shippingCost: d("16.40"))
        m.buyPrice = try #require(m.maxBuyPrice(DecisionRules()))
        #expect(m.netProfit >= 25 && m.roiPercent! >= 100)
        m.buyPrice += d("0.01")
        #expect(m.netProfit < 25 || m.roiPercent! < 100)
    }

    @Test func thresholdsAreInclusiveWithNoGap() {
        func verdict(_ sale: String, buy: Decimal = 0) -> Verdict {
            MarginCalculator(buyPrice: buy, salePrice: d(sale), fees: FeeSchedule()).verdict(DecisionRules())
        }
        #expect(verdict("30") == .buy)
        #expect(verdict("29.99") == .maybe)
        #expect(verdict("15") == .maybe)
        #expect(verdict("14.99") == .pass)
        #expect(verdict("180", buy: 140) == .maybe)   // $40 profit, but under the target ROI
    }

    @Test(arguments: ["5", "25", "33.33"]) func salePriceForProfitIsTheLowestThatWorks(profit: String) throws {
        var m = MarginCalculator(buyPrice: d("7.50"), salePrice: 0, fees: ebayPro, shippingCost: d("12.05"), buyerPaysShipping: true, packaging: 1)
        m.salePrice = try #require(m.salePrice(forProfit: d(profit)))
        #expect(m.netProfit >= d(profit))
        m.salePrice -= d("0.01")
        #expect(m.netProfit < d(profit))
        m.fees.percent = 100
        #expect(m.salePrice(forProfit: 5) == nil)
    }

    @Test func formatsAustralianDollars() {
        #expect(AUD.format(d("1234.5")) == "$1,234.50")
        #expect(AUD.format(45, whole: true) == "$45")
        #expect(AUD.format(d("45.5"), whole: true) == "$45.50")
        #expect(AUD.plain(d("1234.5")) == "1234.50")
        #expect(AUD.fromCents(1999) == d("19.99"))
    }
}
