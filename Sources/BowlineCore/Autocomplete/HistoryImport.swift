import Foundation

/// Parses shell history files into commands, oldest first.
public enum HistoryImport {
    public static func zsh(_ data: Data) -> [String] {
        var out: [String] = []
        var pending: String?
        for sub in text(data).split(separator: "\n", omittingEmptySubsequences: false) {
            var line = String(sub)
            if pending == nil, let r = line.range(of: #"^: \d+:\d+;"#, options: .regularExpression) {
                line.removeSubrange(r)
            }
            let slashes = line.reversed().prefix(while: { $0 == "\\" }).count
            if slashes % 2 == 1 {
                line.removeLast()
                pending = (pending.map { $0 + "\n" } ?? "") + line
                continue
            }
            let cmd = (pending.map { $0 + "\n" } ?? "") + line
            pending = nil
            add(cmd, to: &out)
        }
        if let p = pending { add(p, to: &out) }
        return out
    }

    public static func bash(_ data: Data) -> [String] {
        var out: [String] = []
        for sub in text(data).split(separator: "\n") {
            let line = String(sub)
            if line.range(of: #"^#\d+$"#, options: .regularExpression) != nil { continue }
            add(line, to: &out)
        }
        return out
    }

    private static func text(_ data: Data) -> String { String(decoding: data, as: UTF8.self) }

    private static func add(_ cmd: String, to out: inout [String]) {
        if !cmd.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { out.append(cmd) }
    }
}
