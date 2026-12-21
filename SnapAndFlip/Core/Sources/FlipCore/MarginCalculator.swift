import Foundation

public enum Verdict: String, Codable, CaseIterable, Sendable {
    case buy, maybe, pass, needsPrice
}

/// When an item is worth buying. Editable in Settings.
public struct DecisionRules: Codable, Hashable, Sendable {
    public var greenProfit: Decimal
    public var amberProfit: Decimal
    public var targetROIPercent: Decimal
    public var minimumProfit: Decimal

    public init(greenProfit: Decimal = 30, amberProfit: Decimal = 15, targetROIPercent: Decimal = 100, minimumProfit: Decimal = 25) {
        self.greenProfit = greenProfit; self.amberProfit = amberProfit
        self.targetROIPercent = targetROIPercent; self.minimumProfit = minimumProfit
    }
}

public struct MarginCalculator: Hashable, Sendable {
    public var buyPrice: Decimal
    public var salePrice: Decimal
    public var fees: FeeSchedule
    public var shippingCost: Decimal
    /// The buyer pays postage at cost, on top of the sale price.
    public var buyerPaysShipping: Bool
    public var packaging: Decimal

    public init(buyPrice: Decimal, salePrice: Decimal, fees: FeeSchedule, shippingCost: Decimal = 0,
                buyerPaysShipping: Bool = false, packaging: Decimal = 0) {
        self.buyPrice = buyPrice; self.salePrice = salePrice; self.fees = fees
        self.shippingCost = shippingCost; self.buyerPaysShipping = buyerPaysShipping; self.packaging = packaging
    }

    /// What the platform's percentages are charged on.
    public var feeBase: Decimal {
        salePrice + (buyerPaysShipping && fees.appliesToPostage ? shippingCost : 0)
    }

    /// Rounded to the cent, as it would appear on an invoice.
    public var platformFee: Decimal {
        guard salePrice > 0 else { return 0 }
        return AUD.round((feeBase * fees.percent / 100 + fees.fixed) * gst)
    }

    public var adFee: Decimal {
        guard salePrice > 0 else { return 0 }
        return AUD.round(feeBase * fees.adPercent / 100 * gst)
    }

    private var gst: Decimal { fees.includesGST ? 1 : Decimal(11) / 10 }

    /// Postage the seller is out of pocket for.
    public var shippingNet: Decimal { buyerPaysShipping ? 0 : shippingCost }

    /// Everything left after selling costs, before paying for the item itself.
    public var proceeds: Decimal { salePrice - platformFee - adFee - shippingNet - packaging }

    public var netProfit: Decimal { AUD.round(proceeds - buyPrice) }

    /// Nil when there is no sale price to divide by.
    public var netMarginPercent: Decimal? { salePrice > 0 ? netProfit / salePrice * 100 : nil }

    /// Nil when the item was free: the return is unbounded, not zero.
    public var roiPercent: Decimal? { buyPrice > 0 ? netProfit / buyPrice * 100 : nil }

    /// The most to pay while meeting both the target ROI and the minimum profit, rounded down to
    /// the cent. Nil when the item wouldn't be worth it even for free.
    public func maxBuyPrice(_ rules: DecisionRules) -> Decimal? {
        let forROI = proceeds / (1 + max(0, rules.targetROIPercent) / 100)
        let limit = AUD.round(min(forROI, proceeds - rules.minimumProfit), .down)
        return limit >= 0 && proceeds > 0 ? limit : nil
    }

    /// The lowest sale price that still makes `profit`. Nil if fees make that impossible.
    public func salePrice(forProfit profit: Decimal) -> Decimal? {
        let rate = (fees.percent + fees.adPercent) / 100 * gst
        guard rate < 1 else { return nil }
        let postageFees = buyerPaysShipping && fees.appliesToPostage ? shippingCost * rate : 0
        let costs = buyPrice + profit + shippingNet + packaging + fees.fixed * gst + postageFees
        var trial = self
        trial.salePrice = max(AUD.fromCents(1), AUD.round(costs / (1 - rate), .down))
        // Each fee rounds separately, so the exact answer is within a few cents of the algebra.
        while trial.netProfit < profit { trial.salePrice += AUD.fromCents(1) }
        return trial.salePrice
    }

    /// The money side of the verdict alone; see `Assessment` for how confidence limits it.
    public func verdict(_ rules: DecisionRules) -> Verdict {
        guard salePrice > 0 else { return .needsPrice }
        if netProfit < rules.amberProfit { return .pass }
        guard netProfit >= rules.greenProfit, let limit = maxBuyPrice(rules), buyPrice <= limit else { return .maybe }
        return .buy
    }
}
