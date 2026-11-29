import Foundation

/// Builds password passing strategy for official 7zz 26.05.
/// Empirically verified on 7zz 26.05 (arm64): non-TTY stdin password delivery works reliably for `l`, `x`, `t`, and `a`,
/// keeping passwords out of `ps` argv. Falls back to `-p<password>` only if password contains CR/LF.
struct SevenZipPasswordDelivery: Sendable {
    let extraArguments: [String]
    let stdinData: Data?

    /// For `l`, `x`, `t` commands:
    /// - No password: pass bare `-p` + nullDevice stdin (prevents interactive hang).
    /// - With password: pass password via stdin pipe (`<password>\n`) and omit `-p` from argv.
    static func forReadCommand(password: String?) -> SevenZipPasswordDelivery {
        guard let password, !password.isEmpty else {
            return SevenZipPasswordDelivery(extraArguments: ["-p"], stdinData: nil)
        }
        if password.contains("\n") || password.contains("\r") {
            return SevenZipPasswordDelivery(extraArguments: ["-p\(password)"], stdinData: nil)
        }
        return SevenZipPasswordDelivery(extraArguments: [], stdinData: Data((password + "\n").utf8))
    }

    /// For `a` (create) command:
    /// - No password: no `-p`, nullDevice stdin.
    /// - With password: pass bare `-p` (so 7zz prompts) + `<password>\n` on stdin pipe (zero ps exposure).
    static func forCreateCommand(password: String?) -> SevenZipPasswordDelivery {
        guard let password, !password.isEmpty else {
            return SevenZipPasswordDelivery(extraArguments: [], stdinData: nil)
        }
        if password.contains("\n") || password.contains("\r") {
            return SevenZipPasswordDelivery(extraArguments: ["-p\(password)"], stdinData: nil)
        }
        return SevenZipPasswordDelivery(extraArguments: ["-p"], stdinData: Data((password + "\n").utf8))
    }
}
