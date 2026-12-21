import Foundation

/// Text and codes read on the phone before anything is sent.
public struct CaptureCues: Codable, Hashable, Sendable {
    /// Largest text first.
    public var textLines: [String]
    public var barcodes: [String]

    public init(textLines: [String] = [], barcodes: [String] = []) {
        self.textLines = textLines; self.barcodes = barcodes
    }
}

public struct ValuationRequest: Codable, Hashable, Sendable {
    public var imageBase64: String
    public var cues: CaptureCues

    public init(jpeg: Data, cues: CaptureCues) {
        imageBase64 = jpeg.base64EncodedString(); self.cues = cues
    }
}

/// The backend's answer. Mirrors `Backend/valuation.schema.json`; amounts are whole AUD cents.
public struct Valuation: Codable, Hashable, Sendable {
    public struct Item: Codable, Hashable, Sendable {
        public var identified: Bool
        public var title: String
        public var brand: String?
        public var model: String?
        public var category: String
        public var size: String?
        public var colour: String?
        public var material: String?
        public var condition: Condition
        public var flaws: [String]
        public var keywords: [String]
        public var identificationConfidence: Double
    }

    public enum Condition: String, Codable, CaseIterable, Sendable {
        case newWithTags = "new_with_tags", likeNew = "like_new", good, fair, poor

        public var label: String {
            switch self {
            case .newWithTags: "New with tags"
            case .likeNew: "Like new"
            case .good: "Good used condition"
            case .fair: "Fair, with visible wear"
            case .poor: "Poor, for repair or parts"
            }
        }
    }

    /// Where the price came from. Shown to the user, because the difference matters.
    public enum Basis: String, Codable, Sendable {
        case soldComps = "sold_comps", activeListings = "active_listings", modelEstimate = "model_estimate", none

        public var label: String {
            switch self {
            case .soldComps: "From sold prices"
            case .activeListings: "From asking prices"
            case .modelEstimate: "AI guess, no listings found"
            case .none: "No price found"
            }
        }
    }

    public struct Comp: Codable, Hashable, Sendable {
        public enum Kind: String, Codable, Sendable { case sold, active }
        public var title: String
        public var priceCents: Int
        public var adjustedCents: Int
        public var kind: Kind
        public var marketplace: String
        public var soldDate: String?
        public var url: String?

        public var price: Decimal { AUD.fromCents(priceCents) }
        public var isAustralian: Bool { marketplace == "EBAY_AU" }
        /// Only https links are ever opened.
        public var link: URL? { url.flatMap(URL.init(string:)).flatMap { $0.scheme == "https" ? $0 : nil } }
    }

    public struct Electrical: Codable, Hashable, Sendable {
        public enum Plug: String, Codable, Sendable { case au, foreign, notVisible = "not_visible", none }
        public var isElectrical: Bool
        public var plug: Plug
        public var needsComplianceCheck: Bool

        public var advice: String? {
            guard needsComplianceCheck else { return nil }
            switch plug {
            case .au, .none: return "Mains powered: check the cord, look for the compliance mark (RCM) and test it before selling."
            case .foreign: return "Overseas plug or voltage: it may not run safely on 240 V. Check the rating plate."
            case .notVisible: return "Mains powered, plug not in the photo: check for an Australian plug and a 240 V rating."
            }
        }
    }

    public var schemaVersion: Int
    public var item: Item
    public var searchQuery: String
    public var currency: String
    public var estimatedSoldCents: Int?
    public var lowCents: Int?
    public var highCents: Int?
    public var confidence: Double
    public var basis: Basis
    public var lowLocalCompConfidence: Bool
    public var comps: [Comp]
    public var visiblePriceTagCents: Int?
    public var suggestedParcel: ParcelTier
    public var electrical: Electrical
    public var demandNote: String?
    public var notices: [String]

    public var estimatedSold: Decimal? { estimatedSoldCents.map(AUD.fromCents) }
    public var low: Decimal? { lowCents.map(AUD.fromCents) }
    public var high: Decimal? { highCents.map(AUD.fromCents) }
    public var visiblePriceTag: Decimal? { visiblePriceTagCents.map(AUD.fromCents) }

    /// eBay Australia's own sold-items search, for checking real sold prices by eye.
    public var soldSearchURL: URL? { Self.soldSearchURL(for: searchQuery) }

    public static func soldSearchURL(for query: String) -> URL? {
        guard !query.isEmpty else { return nil }
        var parts = URLComponents(string: "https://www.ebay.com.au/sch/i.html")
        parts?.queryItems = [
            URLQueryItem(name: "_nkw", value: query),
            URLQueryItem(name: "LH_Sold", value: "1"),
            URLQueryItem(name: "LH_Complete", value: "1"),
            URLQueryItem(name: "LH_PrefLoc", value: "1"),
        ]
        return parts?.url
    }
}

/// The verdict the user sees: the margin, held back when the price behind it is shaky.
public struct Assessment: Hashable, Sendable {
    public let verdict: Verdict
    public let margin: MarginCalculator
    public let maxBuyPrice: Decimal?
    /// Why a good-looking margin is only a "maybe".
    public let caution: String?

    /// - Parameter salePriceConfirmed: the user typed the sale price, so the estimate's confidence no longer matters.
    public init(margin: MarginCalculator, rules: DecisionRules, valuation: Valuation?, salePriceConfirmed: Bool) {
        self.margin = margin
        maxBuyPrice = margin.salePrice > 0 ? margin.maxBuyPrice(rules) : nil
        let money = margin.verdict(rules)
        guard money == .buy, !salePriceConfirmed, let valuation else {
            verdict = money; caution = nil
            return
        }
        if valuation.basis == .modelEstimate {
            verdict = .maybe; caution = "No listings found to back this price. Check sold items first."
        } else if valuation.confidence < 0.4 {
            verdict = .maybe; caution = valuation.lowLocalCompConfidence
                ? "Few Australian listings to compare. Check sold items first."
                : "Not sure about this one. Check sold items first."
        } else {
            verdict = .buy; caution = nil
        }
    }
}
