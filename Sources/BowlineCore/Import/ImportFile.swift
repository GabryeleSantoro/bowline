import Foundation

/// Turns an exported file into a preview, whichever program wrote it.
public enum ImportFile {
    public static let maxBytes = 20 * 1024 * 1024

    /// The file's text with LF line ends and no BOM. `regedit` writes UTF-16, MobaXterm Windows-1252.
    public static func decode(_ data: Data) -> String {
        let text: String
        if data.starts(with: [0xFF, 0xFE]) {
            text = String(data: data.dropFirst(2), encoding: .utf16LittleEndian) ?? ""
        } else if data.starts(with: [0xFE, 0xFF]) {
            text = String(data: data.dropFirst(2), encoding: .utf16BigEndian) ?? ""
        } else if let utf8 = String(data: data.starts(with: [0xEF, 0xBB, 0xBF]) ? data.dropFirst(3) : data, encoding: .utf8) {
            text = utf8
        } else {
            text = String(data: data, encoding: .windowsCP1252) ?? String(decoding: data, as: UTF8.self)
        }
        return text.replacingOccurrences(of: "\r\n", with: "\n")
    }

    public static func parse(_ data: Data) throws -> ImportPreview {
        guard data.count <= maxBytes else { throw ToolError(message: "This file is too big to be a list of hosts.") }
        let text = decode(data)
        if text.hasPrefix("Windows Registry Editor") || text.hasPrefix("REGEDIT4") { return PuTTYImport.parse(text) }
        if text.split(separator: "\n").contains(where: MobaXtermImport.isBookmarks) { return MobaXtermImport.parse(text) }
        if text.contains("<VanDyke") { return try SecureCRTImport.parse(text) }
        do {
            return try CSVHosts.parse(text)
        } catch {
            throw ToolError(message: "Bowline can't read this file. It reads CSV, PuTTY (.reg), MobaXterm (.mobaconf, .mxtsessions) "
                + "and SecureCRT (.xml) files. As CSV: \(error)")
        }
    }
}
