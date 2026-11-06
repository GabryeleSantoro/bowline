import Foundation

/// Appends a public key to a remote `authorized_keys`. The remote command is a constant: the path and key
/// arrive on stdin, so nothing user-supplied is ever parsed by the remote shell.
public enum KeyExport {
    public static let defaultPath = "~/.ssh/authorized_keys"

    /// POSIX sh (works under busybox). Creates missing dirs as 0700 and the file as 0600, skips a key that is
    /// already there, and starts a new line when the file doesn't end with one.
    static let script = [
        #"IFS= read -r p; IFS= read -r k"#,
        #"case "$p" in "~/"*) p="$HOME/${p#??}";; esac"#,
        #"umask 077"#,
        #"mkdir -p "$(dirname "$p")" || exit 1"#,
        #"if [ -f "$p" ] && grep -qF "$k" "$p"; then exit 0; fi"#,
        #"if [ -s "$p" ] && [ -n "$(tail -c 1 "$p")" ]; then echo >> "$p"; fi"#,
        #"printf "%s\n" "$k" >> "$p""#,
    ].joined(separator: "; ")

    /// Wrapped in `sh -c` so it runs the same under a remote login shell of fish, csh or zsh.
    public static let remoteCommand = "sh -c '\(script)'"

    public static func input(path: String, publicKey: String) throws -> Data {
        guard !path.isEmpty, !path.contains(where: \.isNewline), !path.hasPrefix("-") else {
            throw ConfigError.invalid(field: "path")
        }
        guard !publicKey.contains(where: \.isNewline) else { throw ConfigError.invalid(field: "publicKey") }
        return Data("\(path)\n\(publicKey)\n".utf8)
    }
}
