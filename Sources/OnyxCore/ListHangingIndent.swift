import Foundation

/// The source prefix of a Markdown list item, up to where the item's own text starts:
/// leading whitespace (spaces or tabs), the marker (-, *, +, 1., 1)), the whitespace
/// after it, and a task checkbox with the whitespace after it. Blockquote markers before
/// the item count as part of the prefix. The editor uses this to hang wrapped
/// continuation lines under the item's text.
public enum ListHangingIndent {
    static let regex = try! NSRegularExpression(
        pattern: #"^[ \t>]*(?:[-*+]|\d{1,9}[.)])(?:[ \t]+\[[^\]\n]\](?:[ \t]+|(?=\n|$))?|[ \t]+|(?=\n|$))"#)

    /// The prefix of a single source line (newline included or not), or nil if it isn't a list item.
    public static func prefix(of line: String) -> String? {
        let ns = line as NSString
        guard let m = regex.firstMatch(in: line, range: NSRange(location: 0, length: ns.length)), m.range.length > 0 else { return nil }
        return ns.substring(with: m.range)
    }
}
