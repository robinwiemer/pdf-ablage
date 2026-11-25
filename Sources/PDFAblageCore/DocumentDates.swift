import Foundation

public struct DocumentDate: Hashable, Comparable, Codable, Sendable {
    public let isoValue: String

    public init?(year: Int, month: Int, day: Int) {
        guard (1...9999).contains(year), (1...12).contains(month), (1...31).contains(day) else { return nil }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        guard let value = calendar.date(from: DateComponents(year: year, month: month, day: day, hour: 12)) else { return nil }
        let check = calendar.dateComponents([.year, .month, .day], from: value)
        guard check.year == year, check.month == month, check.day == day else { return nil }
        isoValue = String(format: "%04d-%02d-%02d", year, month, day)
    }
    public init?(isoValue: String) {
        let parts = isoValue.split(separator: "-", omittingEmptySubsequences: false)
        guard parts.count == 3, parts[0].count == 4, parts[1].count == 2, parts[2].count == 2,
              isoValue.utf8.allSatisfy({ (48...57).contains($0) || $0 == 45 }),
              let year = Int(parts[0]), let month = Int(parts[1]), let day = Int(parts[2]),
              let date = Self(year: year, month: month, day: day) else { return nil }
        self = date
    }
    public init(date: Date) {
        let components = Calendar(identifier: .gregorian).dateComponents([.year, .month, .day], from: date)
        self = Self(year: components.year!, month: components.month!, day: components.day!)!
    }
    public var pickerValue: Date {
        let parts = isoValue.split(separator: "-").compactMap { Int($0) }
        return Calendar(identifier: .gregorian).date(from: DateComponents(year: parts[0], month: parts[1], day: parts[2], hour: 12))!
    }
    public var displayValue: String {
        let parts = isoValue.split(separator: "-")
        return "\(parts[2]).\(parts[1]).\(parts[0])"
    }
    public static func < (lhs: Self, rhs: Self) -> Bool { lhs.isoValue < rhs.isoValue }
    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        let raw = try container.decode(String.self)
        guard let value = Self(isoValue: raw) else { throw DecodingError.dataCorruptedError(in: container, debugDescription: "Ungültiges Dokumentdatum") }
        self = value
    }
    public func encode(to encoder: Encoder) throws { var container = encoder.singleValueContainer(); try container.encode(isoValue) }

    public static func fromFilename(_ filename: String) -> Self? {
        let name = filename.trimmingCharacters(in: .whitespaces)
        let patterns = [
            (#"^([0-9]{2})\.([0-9]{2})\.([0-9]{4})(?=$|[\s._-])"#, false),
            (#"^([0-9]{4})-([0-9]{2})-([0-9]{2})(?=$|[\s._-])"#, true)
        ]
        for (pattern, iso) in patterns {
            guard let regex = try? NSRegularExpression(pattern: pattern),
                  let match = regex.firstMatch(in: name, range: NSRange(name.startIndex..., in: name)) else { continue }
            let values = (1...3).map { Int((name as NSString).substring(with: match.range(at: $0)))! }
            return iso ? Self(year: values[0], month: values[1], day: values[2]) : Self(year: values[2], month: values[1], day: values[0])
        }
        return nil
    }
}

public enum DocumentDateSource: String, Codable, Sendable {
    case pdf, filename, portableCache
    public var label: String {
        switch self { case .pdf: return "Im PDF gespeichert"; case .filename: return "Aus dem Dateinamen erkannt"; case .portableCache: return "Aus der mitübertragenen Datumsliste" }
    }
}

public struct DocumentSort: Codable, Equatable, Sendable {
    public enum Field: String, Codable, CaseIterable, Sendable {
        case documentDate, name, modifiedAt
        public var label: String { switch self { case .documentDate: return "Dokumentdatum"; case .name: return "Dateiname"; case .modifiedAt: return "Änderungsdatum" } }
    }
    public enum Direction: String, Codable, CaseIterable, Sendable { case ascending, descending }
    public var field: Field
    public var direction: Direction
    public init(field: Field = .documentDate, direction: Direction = .descending) { self.field = field; self.direction = direction }
    public static let `default` = Self()
    public var directionLabel: String {
        if field == .name { return direction == .ascending ? "A–Z" : "Z–A" }
        return direction == .ascending ? "Älteste zuerst" : "Neueste zuerst"
    }
    public func ordered(_ a: PDFFile, before b: PDFFile) -> Bool {
        var comparison: ComparisonResult = .orderedSame
        switch field {
        case .documentDate:
            // Undated files always follow dated files, independently of direction.
            if a.documentDate == nil, b.documentDate != nil { return false }
            if a.documentDate != nil, b.documentDate == nil { return true }
            if let x = a.documentDate, let y = b.documentDate, x != y { comparison = x < y ? .orderedAscending : .orderedDescending }
        case .modifiedAt:
            if a.modifiedAt != b.modifiedAt { comparison = a.modifiedAt < b.modifiedAt ? .orderedAscending : .orderedDescending }
        case .name: comparison = Self.compareNames(a.name, b.name)
        }
        if comparison != .orderedSame { return direction == .ascending ? comparison == .orderedAscending : comparison == .orderedDescending }
        let name = Self.compareNames(a.name, b.name)
        if name != .orderedSame { return name == .orderedAscending }
        return a.url.path.compare(b.url.path, options: .literal) == .orderedAscending
    }
    private static func compareNames(_ a: String, _ b: String) -> ComparisonResult {
        a.compare(b, options: [.numeric, .caseInsensitive, .diacriticInsensitive], range: nil, locale: Locale(identifier: "de_DE"))
    }
}
