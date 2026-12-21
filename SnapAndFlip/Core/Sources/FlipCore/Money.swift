import Foundation

/// All money is `Decimal` AUD. It crosses the network as whole cents, so it never passes through `Double`.
public enum AUD {
    public static let locale = Locale(identifier: "en_AU")

    public static func fromCents(_ cents: Int) -> Decimal { Decimal(cents) / 100 }

    public static func round(_ value: Decimal, _ mode: NSDecimalNumber.RoundingMode = .plain) -> Decimal {
        var input = value, output = Decimal()
        NSDecimalRound(&output, &input, 2, mode)
        return output
    }

    /// "$45.00", or "$45" with `whole` when there are no cents to show.
    public static func format(_ value: Decimal, whole: Bool = false) -> String {
        let rounded = round(value)
        let digits = whole && rounded == wholeDollars(rounded) ? 0 : 2
        return rounded.formatted(.currency(code: "AUD").locale(locale).precision(.fractionLength(digits)))
    }

    /// Plain "45.00" for pasting into a listing form's price field.
    public static func plain(_ value: Decimal) -> String {
        round(value).formatted(.number.locale(Locale(identifier: "en_US_POSIX")).grouping(.never).precision(.fractionLength(2)))
    }

    static func wholeDollars(_ value: Decimal, _ mode: NSDecimalNumber.RoundingMode = .plain) -> Decimal {
        var input = value, output = Decimal()
        NSDecimalRound(&output, &input, 0, mode)
        return output
    }
}
