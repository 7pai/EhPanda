import Foundation

public enum DiagnosticLogSanitizer: Sendable {
    // Cookie names are site-defined and authorization schemes may contain spaces. Consume the
    // entire header value including folded continuation lines, regardless of scheme or cookie name.
    private static let header = #"(?i)\b((?:set-cookie|cookie|authorization)["']?[ \t]*:)[^\r\n]*(?:\R[ \t]+[^\r\n]*)*"#
    private static let keys = "ipb_member_id|ipb_pass_hash|igneous|sk|cf_clearance|password|pass|token|"
        + "access_token|refresh_token|apikey|apiuid|username|uid"
    // Quoted diagnostic fields can contain both spaces and escaped quotes. A broken closing quote
    // consumes the remainder of that line. Unquoted query values end at separators or whitespace.
    private static let value = #"(?:\"[^\"\\\r\n]*+(?:\\.[^\"\\\r\n]*+)*+\"?|'[^'\\\r\n]*+(?:\\.[^'\\\r\n]*+)*+'?)?"#
        + #"[^\s;&]*"#
    private static let credential = #"(?i)\b((?:\#(keys))["']?[ \t]*[=:][ \t]*)"# + value
    private static let homeName = #"(/(?:Users|home)/)(?:[^/"'\r\n]+(?=/)|[^/\s"']+)"#

    public static func sanitize(_ text: String) -> String {
        text
            .replacingOccurrences(of: header, with: "$1 [REDACTED]", options: .regularExpression)
            .replacingOccurrences(of: credential, with: "$1[REDACTED]", options: .regularExpression)
            .replacingOccurrences(of: homeName, with: "$1[REDACTED]", options: .regularExpression)
    }
}
