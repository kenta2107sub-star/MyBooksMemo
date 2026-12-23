import Foundation

/// 端末の暦や地域の設定に左右されず、西暦・半角数字で日付を文字列にする。
/// `DateFormatter`の既定値は端末設定に従うため、和暦の端末では`yyyy`が「0008」になる。
enum GregorianDateFormatter {
    static func string(from date: Date, format: String, timeZone: TimeZone = .current) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.timeZone = timeZone
        formatter.dateFormat = format
        return formatter.string(from: date)
    }
}
