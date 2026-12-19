import Testing
import PhotoCTLCore

struct TerminalTextTests {
    @Test func replacesEscapeSequencesButKeepsColumns() {
        let title = "Trip\u{1B}]52;c;ZXZpbA==\u{07}\u{9B}2J\nnext"
        let line = TerminalText.safe("42\tuser\t3\t\(title)")
        #expect(line == "42\tuser\t3\tTrip\u{FFFD}]52;c;ZXZpbA==\u{FFFD}\u{FFFD}2J\u{FFFD}next")
        #expect(TerminalText.safe("Café 🏖️") == "Café 🏖️")
    }
}
