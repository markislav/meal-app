import Foundation

/// What a platform takes from the seller. Percentages are whole numbers: 13.4 means 13.4%.
public struct FeeSchedule: Codable, Hashable, Sendable {
    public var percent: Decimal
    public var fixed: Decimal
    /// Promoted Listings or boosting, if the seller opts in.
    public var adPercent: Decimal
    /// eBay charges its percentage on the whole order, including postage the buyer pays.
    public var appliesToPostage: Bool
    /// Australian platforms quote fees with GST included. Turn off for one that adds 10% on top.
    public var includesGST: Bool

    public init(percent: Decimal = 0, fixed: Decimal = 0, adPercent: Decimal = 0,
                appliesToPostage: Bool = true, includesGST: Bool = true) {
        self.percent = percent; self.fixed = fixed; self.adPercent = adPercent
        self.appliesToPostage = appliesToPostage; self.includesGST = includesGST
    }
}

/// Starting values, editable in the app. Rates as published in 2026; see README for sources.
public struct FeePresetSeed: Sendable, Identifiable {
    public let key: String
    public let name: String
    public let note: String
    public let schedule: FeeSchedule
    public var id: String { key }

    public static let ebayFree = "ebay-au-private"
    public static let facebookPickup = "facebook-pickup"

    public static let all: [FeePresetSeed] = [
        .init(key: ebayFree, name: "eBay Australia (private)",
              note: "Free selling for private sellers with up to $25,000 in sales over 12 months.",
              schedule: FeeSchedule()),
        .init(key: "ebay-au-pro", name: "eBay Australia (Pro Starter)",
              note: "For sellers over $25,000 a year. 13.4% including GST in most categories.",
              schedule: FeeSchedule(percent: Decimal(134) / 10, fixed: Decimal(30) / 100)),
        .init(key: facebookPickup, name: "Facebook Marketplace (pickup)",
              note: "No fees on local pickup.",
              schedule: FeeSchedule()),
        .init(key: "facebook-shipped", name: "Facebook Marketplace (posted)",
              note: "Enter the rate Facebook shows you, if it charges one.",
              schedule: FeeSchedule()),
        .init(key: "depop-au", name: "Depop Australia",
              note: "No selling fee since July 2026; payment processing still applies.",
              schedule: FeeSchedule(percent: Decimal(26) / 10, fixed: Decimal(30) / 100)),
    ]
}

/// Australia Post satchels. Weights are a sizing guide; flat-rate satchels are priced by size up to 5 kg.
public enum ParcelTier: String, Codable, CaseIterable, Sendable, Identifiable {
    case small, medium, large, extraLarge = "extra_large", pickupOnly = "pickup_only"

    public var id: String { rawValue }

    public var name: String {
        switch self {
        case .small: "Small (up to 500 g)"
        case .medium: "Medium (up to 1 kg)"
        case .large: "Large (up to 3 kg)"
        case .extraLarge: "Extra large (up to 5 kg)"
        case .pickupOnly: "Pickup only"
        }
    }

    /// Prepaid Parcel Post satchel prices from 1 July 2026.
    public var defaultRate: Decimal {
        switch self {
        case .small: AUD.fromCents(1205)
        case .medium: AUD.fromCents(1640)
        case .large: AUD.fromCents(2070)
        case .extraLarge: AUD.fromCents(2495)
        case .pickupOnly: 0
        }
    }
}
