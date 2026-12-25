import Foundation
import UsualMailKit

/// The list of the amounts that goes with a month's receipts and invoices: a file any spreadsheet opens, with a line for
/// each mail in the order they came. It adds nothing up: an invoice and the receipt for it are two lines, and currencies
/// differ.
enum PapersList {
    struct Line {
        let paper: Paper
        /// What the folder calls what it brought.
        let files: [String]
    }

    static let columns = [
        "Date", "Type", "From", "What for", "Amount", "Currency", "Status", "Due", "Files", "Subject", "Address",
    ]

    /// Where numbers have a decimal comma, spreadsheets take a semicolon between two cells. The mark at its start says
    /// that it is UTF-8, which Excel wouldn't see otherwise.
    static func csv(_ lines: [Line], timeZone: TimeZone = .current, locale: Locale = .current) -> Data {
        let comma = locale.decimalSeparator == ","
        let rows = [columns] + lines.map { cells($0, comma: comma, timeZone: timeZone) }
        let text = rows.map { row in
            row.map { quoted($0, comma ? ";" : ",") }.joined(separator: comma ? ";" : ",") + "\r\n"
        }
        return Data(("\u{FEFF}" + text.joined()).utf8)
    }

    private static func cells(_ line: Line, comma: Bool, timeZone: TimeZone) -> [String] {
        let paper = line.paper
        let amount = PapersWords.signed(paper)
        return [
            PapersWords.date(paper, timeZone),
            WhyWords.title(paper.category),
            words(PapersWords.party(paper)),
            words(HomeWords.oneLine(paper.payment?.what ?? "")),
            amount.map { number($0, comma: comma) } ?? "",
            words(amount?.currency ?? ""),
            status(paper),
            words(paper.payment?.dueDate ?? ""),
            words(line.files.joined(separator: "; ")),
            words(HomeWords.oneLine(paper.subject)),
            words(paper.from.email),
        ]
    }

    /// Where the money stands, only where the mail says it: the tab takes an invoice for unpaid, which a book shouldn't.
    private static func status(_ paper: Paper) -> String {
        guard let payment = paper.payment, payment.state != nil || payment.refund else { return "" }
        return PaymentWords.Standing(payment, invoice: paper.category == .invoice).verb
    }

    /// "1240.00" or "1240,00": a number to a spreadsheet, whatever its language.
    private static func number(_ amount: Payment.Amount, comma: Bool) -> String {
        let digits = PaymentWords.minorDigits(of: amount.currency)
        let value = Decimal(amount.minor) / pow(Decimal(10), digits)
        let style = Decimal.FormatStyle(locale: Locale(identifier: comma ? "de_DE" : "en_US")).grouping(.never)
        return value.formatted(style.precision(.fractionLength(digits)))
    }

    /// What a sender or a model wrote, never taken for a formula: a spreadsheet works out a cell that starts with one of
    /// these signs, or with their wide form. Sign by sign, as it reads them: with a combining mark behind it, "=" is
    /// another character to Swift.
    private static func words(_ text: String) -> String {
        text.unicodeScalars.first.map("=+-@\t\r\n＝＋－＠".unicodeScalars.contains) == true ? "'\(text)" : text
    }

    private static func quoted(_ cell: String, _ separator: Unicode.Scalar) -> String {
        let signs = cell.unicodeScalars
        guard signs.contains(where: { $0 == separator || $0 == "\"" || CharacterSet.newlines.contains($0) }) else {
            return cell
        }
        return "\"" + signs.map { $0 == "\"" ? "\"\"" : String($0) }.joined() + "\""
    }
}
