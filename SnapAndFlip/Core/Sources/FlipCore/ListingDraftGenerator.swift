import Foundation

public enum ListingPlatform: String, Codable, CaseIterable, Sendable {
    case ebay, facebook

    public var name: String { self == .ebay ? "eBay Australia" : "Facebook Marketplace" }
    /// Where to paste the draft. Neither site accepts a prefilled listing from another app.
    public var newListingURL: URL {
        URL(string: self == .ebay ? "https://www.ebay.com.au/sell" : "https://www.facebook.com/marketplace/create/item")!
    }
}

public struct ItemSpecific: Codable, Hashable, Sendable {
    public var name: String
    public var value: String
    public init(name: String, value: String) { self.name = name; self.value = value }
}

public struct ListingContent: Codable, Hashable, Sendable {
    public var platform: ListingPlatform
    public var title: String
    public var body: String
    public var html: String?
    public var specifics: [ItemSpecific]
    public var price: Decimal
    /// The lowest offer to accept.
    public var floor: Decimal
    public var strategy: String
}

public struct ListingOptions: Hashable, Sendable {
    public var suburb: String
    public var noHolds: Bool
    public var acceptsPayID: Bool
    public init(suburb: String = "", noHolds: Bool = true, acceptsPayID: Bool = true) {
        self.suburb = suburb; self.noHolds = noHolds; self.acceptsPayID = acceptsPayID
    }
}

/// Writes drafts from what was actually identified. It never invents a detail: anything unknown is
/// left out, or marked in [brackets] for the seller to fill in.
public struct ListingDraftGenerator: Sendable {
    public static let ebayTitleLimit = 80

    public var valuation: Valuation
    public var margin: MarginCalculator
    public var minimumProfit: Decimal
    public var options: ListingOptions

    public init(valuation: Valuation, margin: MarginCalculator, minimumProfit: Decimal, options: ListingOptions = .init()) {
        self.valuation = valuation; self.margin = margin; self.minimumProfit = minimumProfit; self.options = options
    }

    public func draft(for platform: ListingPlatform) -> ListingContent {
        platform == .ebay ? ebay() : facebook()
    }

    private var item: Valuation.Item { valuation.item }

    // MARK: eBay

    func ebay() -> ListingContent {
        let (price, floor) = pricing
        let paragraphs = ebayParagraphs
        return ListingContent(
            platform: .ebay, title: ebayTitle, body: paragraphs.map(\.plain).joined(separator: "\n\n"),
            html: paragraphs.map(\.html).joined(separator: "\n"), specifics: specifics, price: price, floor: floor,
            strategy: "Buy It Now at \(AUD.format(price)) with Best Offer on. Decline anything under \(AUD.format(floor))."
        )
    }

    /// Most-searched words first; whole words only, each used once.
    var ebayTitle: String {
        let condition: String? = switch item.condition {
        case .newWithTags: "BNWT"
        case .likeNew: "Like New"
        case .poor: "For Repair"
        case .good, .fair: nil
        }
        // "AU 12 (US 8)" becomes "Size AU 12": the conversion belongs in the specifics.
        let size = item.size.map { $0.prefix { $0 != "(" }.trimmingCharacters(in: .whitespaces) }
            .map { $0.localizedCaseInsensitiveContains("size") ? $0 : "Size \($0)" }
        let phrases = [item.brand, item.model, item.title, size, item.colour, condition, item.material].compactMap { $0 } + item.keywords
        var used = Set<String>(), title = ""
        for phrase in phrases {
            var addition: [String] = []
            for word in phrase.split(whereSeparator: \.isWhitespace).map(String.init) {
                let key = LocalCues.key(word)
                guard !key.isEmpty, !used.contains(key) else { continue }
                let candidate = ([title] + addition + [word]).filter { !$0.isEmpty }.joined(separator: " ")
                guard candidate.count <= Self.ebayTitleLimit else { break }
                addition.append(word)
                used.insert(key)
            }
            title = ([title] + addition).filter { !$0.isEmpty }.joined(separator: " ")
        }
        // "Size" on its own means the size itself didn't fit.
        if title.hasSuffix(" Size") { title.removeLast(5) }
        return title
    }

    var specifics: [ItemSpecific] {
        let pairs: [(String, String?)] = [
            ("Brand", item.brand ?? "Unbranded"), ("Model", item.model), ("Colour", item.colour), ("Size", item.size),
            ("Condition", item.condition.label), ("Material", item.material),
        ]
        return pairs.compactMap { name, value in value.map { ItemSpecific(name: name, value: $0) } }
    }

    private struct Paragraph {
        var heading: String?
        var lines: [String]
        var isList = false

        var plain: String { ([heading].compactMap { $0 } + lines.map { isList ? "- \($0)" : $0 }).joined(separator: "\n") }
        var html: String {
            let title = heading.map { "<h3>\(Self.escape($0))</h3>" } ?? ""
            let content = isList
                ? "<ul>" + lines.map { "<li>\(Self.escape($0))</li>" }.joined() + "</ul>"
                : lines.map { "<p>\(Self.escape($0))</p>" }.joined()
            return title + content
        }
        static func escape(_ s: String) -> String {
            s.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;")
                .replacingOccurrences(of: ">", with: "&gt;").replacingOccurrences(of: "\"", with: "&quot;")
        }
    }

    private var ebayParagraphs: [Paragraph] {
        var result = [Paragraph(lines: [item.title + "."])]
        result.append(Paragraph(heading: "Details", lines: specifics.map { "\($0.name): \($0.value)" }, isList: true))
        result.append(Paragraph(heading: "Condition", lines: conditionLines))
        result.append(Paragraph(heading: "Measurements", lines: measurements, isList: true))
        result.append(Paragraph(heading: "Postage", lines: [
            valuation.suggestedParcel == .pickupOnly
                ? "Local pickup only\(options.suburb.isEmpty ? "" : " from \(options.suburb)")."
                : "Sent within Australia by Australia Post with tracking. Happy to combine postage on multiple items.",
        ]))
        return result
    }

    private var conditionLines: [String] {
        var lines = ["Pre-owned. \(item.condition.label)."]
        if item.condition == .newWithTags { lines = ["New with tags attached."] }
        lines.append(item.flaws.isEmpty ? "[Check the item over and list any flaws here.]" : "Please note: \(item.flaws.joined(separator: "; ")).")
        if valuation.electrical.isElectrical {
            lines.append("[Electrical: state whether it has been tested, and its plug and voltage.]")
        }
        return lines
    }

    private var measurements: [String] {
        let category = item.category.lowercased()
        let names: [String] = if ["shoe", "boot", "footwear"].contains(where: category.contains) {
            ["Insole length", "Heel height"]
        } else if ["pant", "jean", "skirt", "short"].contains(where: category.contains) {
            ["Waist", "Rise", "Inseam or length"]
        } else if ["cloth", "dress", "jacket", "coat", "top", "shirt", "knit"].contains(where: category.contains) {
            ["Pit to pit", "Length", "Sleeve"]
        } else {
            ["Height", "Width", "Depth"]
        }
        return names.map { "\($0): [__ cm]" }
    }

    // MARK: Facebook

    func facebook() -> ListingContent {
        let (price, floor) = pricing
        var title = item.title
        if let brand = item.brand, !LocalCues.key(title).contains(LocalCues.key(brand)) { title = "\(brand) \(title)" }
        if let size = item.size { title += ", size \(size)" }

        var lines = ["\(title). \(item.condition.label)."]
        if !item.flaws.isEmpty { lines.append("Heads up: \(item.flaws.joined(separator: "; ").lowercasedFirst).") }
        if valuation.electrical.isElectrical { lines.append("[Say whether you've tested it.]") }
        lines.append("Pickup from \(options.suburb.isEmpty ? "[suburb]" : options.suburb)."
                     + (valuation.suggestedParcel == .pickupOnly ? "" : " Can post at buyer's cost."))
        lines.append(options.acceptsPayID ? "Cash or PayID on pickup." : "Cash on pickup.")
        if options.noHolds { lines.append("No holds, first to pick up gets it.") }
        return ListingContent(platform: .facebook, title: title, body: lines.joined(separator: "\n"), html: nil, specifics: [],
                              price: price, floor: floor,
                              strategy: "List at \(AUD.format(price)) and expect haggling. Don't go under \(AUD.format(floor)).")
    }

    // MARK: Price

    /// A little above the expected price to leave room for offers, and never below the target profit.
    var pricing: (price: Decimal, floor: Decimal) {
        let expected = margin.salePrice
        let needed = margin.salePrice(forProfit: minimumProfit) ?? expected
        // An item that can't reach the target profit still needs a sensible floor.
        let floor = AUD.wholeDollars(max(needed <= expected ? needed : 0, expected * Decimal(85) / 100), .up)
        let asking = AUD.wholeDollars(max(expected * Decimal(110) / 100, floor), .up)
        return (max(asking - AUD.fromCents(5), floor), floor)
    }
}

private extension String {
    var lowercasedFirst: String { prefix(1).lowercased() + dropFirst() }
}
