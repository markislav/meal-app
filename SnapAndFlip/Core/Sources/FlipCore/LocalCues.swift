import Foundation

/// Quick reading of on-device text, for the HUD shown while the valuation is on its way.
public enum LocalCues {
    static let brands = [
        "Country Road", "Gorman", "R.M. Williams", "Driza-Bone", "Akubra", "Zimmermann", "Scanlan Theodore", "Trenery", "Witchery",
        "Sportscraft", "Bonds", "Billabong", "Rip Curl", "Quiksilver", "Mambo", "Ugg", "Blundstone", "Kathmandu", "Macpac",
        "Sunbeam", "Breville", "Kambrook", "Diana", "Wembley Ware", "Bendigo Pottery", "Crown Lynn", "Pyrex", "Le Creuset",
        "Royal Doulton", "Wedgwood", "Noritake", "Levi's", "Nike", "Adidas", "Patagonia", "The North Face", "Ralph Lauren",
        "Burberry", "Lego", "Nintendo", "Sony", "Penguin", "Tupperware",
    ]

    static func key(_ s: String) -> String { String(s.lowercased().filter { $0.isLetter || $0.isNumber }) }

    /// A known brand if one is printed, otherwise the largest readable line.
    public static func headline(_ cues: CaptureCues) -> String? {
        for line in cues.textLines {
            let words = line.split { !($0.isLetter || $0.isNumber || $0 == "." || $0 == "'" || $0 == "-") }.map { key(String($0)) }
            for brand in brands {
                // Whole words only: "Diana" shouldn't match "Indiana".
                let target = key(brand)
                for start in words.indices {
                    var joined = ""
                    for word in words[start...] {
                        joined += word
                        if joined == target { return brand }
                        if joined.count >= target.count { break }
                    }
                }
            }
        }
        if let isbn = cues.barcodes.first(where: isISBN) { return "ISBN \(isbn)" }
        if let line = cues.textLines.first(where: { $0.filter(\.isLetter).count >= 3 }) { return String(line.prefix(40)) }
        return cues.barcodes.isEmpty ? nil : "Barcode found"
    }

    /// A 13-digit book barcode with a valid check digit.
    public static func isISBN(_ code: String) -> Bool {
        let digits = code.compactMap(\.wholeNumberValue)
        guard code.count == 13, digits.count == 13, code.hasPrefix("978") || code.hasPrefix("979") else { return false }
        return digits.enumerated().reduce(0) { $0 + $1.element * ($1.offset.isMultiple(of: 2) ? 1 : 3) }.isMultiple(of: 10)
    }
}
