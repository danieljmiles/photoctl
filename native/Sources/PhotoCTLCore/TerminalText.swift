/// Makes library text safe to print in a terminal.
///
/// Titles, filenames, captions, and keywords can come from other people
/// through shared albums. An escape sequence hidden in one could rewrite
/// what the user sees, so human output replaces control characters before
/// printing. Tabs stay: they separate the columns.
public enum TerminalText {
    public static func safe(_ line: String) -> String {
        var scalars = String.UnicodeScalarView()
        for scalar in line.unicodeScalars {
            let value = scalar.value
            let control = (value < 0x20 && value != 0x09) || (0x7F...0x9F).contains(value)
            scalars.append(control ? "\u{FFFD}" : scalar)
        }
        return String(scalars)
    }
}
