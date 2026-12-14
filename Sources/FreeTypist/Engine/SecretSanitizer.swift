import Foundation

/// Best-effort detection. Secure fields and excluded apps must be skipped before reading them.
public struct SecretSanitizer: Sendable {
    public static func isPrivateWindow(_ title: String?) -> Bool {
        guard let title else { return false }
        let lower = title.lowercased()
        return ["private browsing", "private window", "incognito", "inprivate"].contains {
            lower.contains($0)
        }
    }

    private static let patterns: [(name: String, regex: NSRegularExpression)] = {
        let rawPatterns: [(String, String)] = [
            ("Private Key", #"-----BEGIN [A-Z0-9 ]*PRIVATE KEY-----[\s\S]*?(?:-----END [A-Z0-9 ]*PRIVATE KEY-----|\z)"#),
            ("AWS Key", "\\b(?:AKIA|ASIA)[0-9A-Z]{16}\\b"),
            ("Stripe Key", "\\b(?:sk|rk)_(?:live|test)_[0-9A-Za-z]{16,}\\b"),
            ("OpenAI Key", "\\bsk-(?:proj-)?[0-9A-Za-z_-]{20,}\\b"),
            ("GitHub Token", #"\b(?:gh[pousr]|github_pat)_[0-9A-Za-z_]{12,}"#),
            ("Google API Key", "\\bAIza[0-9A-Za-z_-]{35}\\b"),
            ("Slack Token", "\\bxox[baprs]-[0-9A-Za-z-]{10,}\\b"),
            ("JWT Token", "\\beyJ[0-9A-Za-z_-]{8,}\\.[0-9A-Za-z_-]{8,}\\.[0-9A-Za-z_-]{8,}\\b"),
            ("URL Credentials", #"\b[A-Za-z][A-Za-z0-9+.\-]{0,31}://[^\s/:@]+:[^\s/@]+@"#),
            ("HTTP Credentials", #"(?i)\bbearer\h+[\w+./=~-]{8,}"#),
            ("Password Assignment", #"(?i)(\b(?:pass(?:word|wort|wd|phrase)?|pwd|kennwort|secret|(?:api|access|private)[_-]?key|client[_-]?secret|(?:(?:access|refresh|auth|id)[_-]?)?token|authorization|(?:set-)?cookie)["']?\h*[:=]\h*)[^\r\n]+"#),
            ("Shell Export Secret", #"(?m)^(\h*(?:export\h+)?[A-Z][A-Z0-9_]*(?:KEY|TOKEN|SECRET|PASS|PWD|AUTH)[A-Z0-9_]*\h*=\h*)[^\r\n]+"#)
        ]
        return rawPatterns.map { name, pattern in
            // A malformed built-in pattern must fail tests, never silently disable a check.
            (name, try! NSRegularExpression(pattern: pattern))
        }
    }()

    public static func sanitize(_ input: String) -> (sanitized: String, redactedTypes: [String]) {
        guard !input.isEmpty else { return (input, []) }
        var result = input
        var detected: [String] = []

        for (name, regex) in patterns {
            let range = NSRange(result.startIndex..<result.endIndex, in: result)
            if regex.firstMatch(in: result, options: [], range: range) != nil {
                detected.append(name)
                if name == "Password Assignment" || name == "Shell Export Secret" {
                    result = regex.stringByReplacingMatches(in: result, options: [], range: range, withTemplate: "$1[REDACTED]")
                } else {
                    result = regex.stringByReplacingMatches(in: result, options: [], range: range, withTemplate: "[REDACTED]")
                }
            }
        }
        return (result, detected)
    }

    public static func containsSecrets(_ input: String) -> Bool {
        guard !input.isEmpty else { return false }
        let range = NSRange(location: 0, length: input.utf16.count)
        return patterns.contains { $0.regex.firstMatch(in: input, range: range) != nil }
    }
}
