import Foundation

/// The panel's quick filter: which rows a typed text keeps.
///
/// - `terms` (normal mode): the text is split at spaces and a name must contain every part, in
///   any order ("rep 2024" keeps "2024 Report.pdf"). Matching ignores case, accents and
///   full/half width, so "cafe" keeps "Café" and "ａｂｃ" keeps "abc".
/// - `regex`: a regular expression searched anywhere in the name, ignoring case ("^img_\d+",
///   "\.(jpe?g|png)$").
public struct NameFilter: Sendable, Hashable {
    public enum Mode: Sendable, Hashable {
        case terms
        case regex
    }

    public struct InvalidPattern: Error, LocalizedError {
        public let message: String
        public var errorDescription: String? { message }
    }

    public let text: String
    public let mode: Mode
    private let terms: [String]
    private let regex: SendableRegex?

    /// Nil when the text filters nothing (empty, or only spaces in normal mode). Throws
    /// `InvalidPattern` for a regular expression that doesn't compile.
    public init?(_ text: String, mode: Mode = .terms) throws {
        self.text = text
        self.mode = mode
        switch mode {
        case .terms:
            terms = text.split(whereSeparator: \.isWhitespace).map { Self.fold(String($0)) }
            regex = nil
            if terms.isEmpty { return nil }
        case .regex:
            terms = []
            if text.isEmpty { return nil }
            do {
                regex = SendableRegex(try NSRegularExpression(pattern: text, options: [.caseInsensitive]))
            } catch {
                throw InvalidPattern(message: "Invalid regular expression")
            }
        }
    }

    public func matches(_ name: String) -> Bool {
        if let regex {
            return regex.value.firstMatch(in: name, range: NSRange(name.startIndex..., in: name)) != nil
        }
        let name = Self.fold(name)
        return terms.allSatisfy { name.contains($0) }
    }

    private static func fold(_ string: String) -> String {
        string.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil)
    }

    public static func == (lhs: NameFilter, rhs: NameFilter) -> Bool {
        lhs.text == rhs.text && lhs.mode == rhs.mode
    }

    public func hash(into hasher: inout Hasher) {
        hasher.combine(text)
        hasher.combine(mode)
    }
}

/// NSRegularExpression is immutable and documented as safe to use from any thread.
private struct SendableRegex: @unchecked Sendable {
    let value: NSRegularExpression
    init(_ value: NSRegularExpression) { self.value = value }
}
