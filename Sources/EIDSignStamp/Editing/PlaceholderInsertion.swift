import Foundation

/// Inserting a placeholder chip into the text being edited.
public enum PlaceholderInsertion {
    /// `token` replaces `range` (the selection, or an empty range at the caret); nil appends it. Returns the new text
    /// and the caret just after the token.
    public static func insert(_ token: String, into text: String, replacing range: Range<String.Index>?)
        -> (text: String, caret: String.Index)
    {
        let range = range ?? text.endIndex..<text.endIndex
        let head = String(text[..<range.lowerBound]) + token
        let result = head + text[range.upperBound...]
        // Count in scalars: a token next to a combining mark must not shift the caret.
        let caret = result.unicodeScalars.index(result.startIndex, offsetBy: head.unicodeScalars.count)
        return (result, caret)
    }
}
