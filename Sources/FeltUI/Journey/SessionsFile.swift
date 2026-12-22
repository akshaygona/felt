import CoreTransferable
import Foundation
import PokerKit

/// Every session as a spreadsheet file, for the share sheet.
struct SessionsFile: Transferable {
    let sessions: [Session]

    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(exportedContentType: .commaSeparatedText) { file in
            let url = URL.temporaryDirectory.appending(path: "Felt sessions.csv")
            // The mark in front tells Excel that this is UTF-8. Without it, curly quotes and accents turn to garbage.
            try Data("\u{FEFF}\(csv(file.sessions))".utf8).write(to: url)
            return SentTransferredFile(url)
        }
    }
}

/// One line per session, oldest first. Fields that are not known yet stay empty.
func csv(_ sessions: [Session], timeZone: TimeZone = .current) -> String {
    let day = Date.ISO8601FormatStyle(timeZone: timeZone).year().month().day()
    func number(_ value: Double?) -> String { value.map { String(format: "%.2f", $0) } ?? "" }
    func dollars(_ cents: Int?) -> String { number(cents.map { Double($0) / 100 }) }
    let rows = sessions.sorted { $0.start < $1.start }.map {
        [$0.start.formatted(day), $0.title, "\(dollars($0.smallBlind))/\(dollars($0.bigBlind))", number($0.length.map { $0 / 3600 }),
         dollars($0.moneyIn), dollars($0.moneyOut), dollars($0.net), $0.notes]
    }
    return ([["Date", "Title", "Stakes", "Hours", "Money in", "Money out", "Result", "Notes"]] + rows)
        .map { $0.map(quoted).joined(separator: ",") + "\r\n" }.joined()
}

private func quoted(_ field: String) -> String {
    guard field.contains(where: { $0 == "," || $0 == "\"" || $0.isNewline }) else { return field }
    return "\"" + field.replacing("\"", with: "\"\"") + "\""
}
