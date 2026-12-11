import Testing
@testable import CatCore

struct NameFilterTests {
    @Test(arguments: ["", " ", "   "])
    func blankTextIsNoFilter(_ text: String) throws {
        #expect(try NameFilter(text) == nil)
    }

    @Test func emptyRegexIsNoFilter() throws {
        #expect(try NameFilter("", mode: .regex) == nil)
    }

    @Test(arguments: [
        ("rep", "Report.pdf", true),
        ("PDF", "report.pdf", true),
        ("xyz", "report.pdf", false),
        ("cafe", "Café.txt", true),
        ("ａｂｃ", "abc.txt", true),
        ("指南", "接入指南.docx", true),
        // Every part, in any order.
        ("rep 2024", "2024 Report.pdf", true),
        ("2024   rep", "Report 2024.pdf", true),
        ("rep 2025", "2024 Report.pdf", false),
        // Wildcards are plain characters here.
        ("*.txt", "notes.txt", false),
    ])
    func termsMustAllBeContained(_ text: String, _ name: String, _ expected: Bool) throws {
        #expect(try NameFilter(text)!.matches(name) == expected)
    }

    @Test(arguments: [
        ("\\.txt$", "notes.TXT", true),
        ("\\.txt$", "notes.txt.bak", false),
        ("^img_\\d{4}\\.jpg$", "IMG_0042.jpg", true),
        ("^img_\\d{4}\\.jpg$", "img_42.jpg", false),
        ("\\.(jpe?g|png)$", "photo.jpeg", true),
        ("a b", "a b c", true),
        ("a b", "ab", false),
    ])
    func regexSearchesTheName(_ pattern: String, _ name: String, _ expected: Bool) throws {
        #expect(try NameFilter(pattern, mode: .regex)!.matches(name) == expected)
    }

    @Test func invalidRegexThrows() {
        #expect(throws: NameFilter.InvalidPattern.self) { try NameFilter("(a|b", mode: .regex) }
    }

    @Test func sameTextInAnotherModeIsAnotherFilter() throws {
        #expect(try NameFilter("a.b") != NameFilter("a.b", mode: .regex))
    }
}
