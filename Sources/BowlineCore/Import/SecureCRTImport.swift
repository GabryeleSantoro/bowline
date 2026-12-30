import Foundation

/// Sessions from SecureCRT's Tools → Export Settings (XML). Names follow VanDyke's own import scripts.
public enum SecureCRTImport {
    public static func parse(_ text: String) throws -> ImportPreview {
        // An export has no DTD; refusing one rules out entity tricks (local file reads, expansion bombs).
        guard text.range(of: "<!DOCTYPE", options: .caseInsensitive) == nil else {
            throw ToolError(message: "This isn't a SecureCRT export: it contains a DOCTYPE.")
        }
        // The declared encoding no longer applies: the text is already decoded.
        let body = text.replacingOccurrences(of: #"^\s*<\?xml[^>]*\?>"#, with: "", options: .regularExpression)
        // XMLDocument and `walk` recurse, so a file nested thousands deep would overflow the stack.
        let depth = DepthCheck()
        let scanner = XMLParser(data: Data(body.utf8))
        scanner.delegate = depth
        scanner.parse()
        guard depth.deepest <= DepthCheck.limit else { throw ToolError(message: "This SecureCRT file is nested too deeply.") }
        let document: XMLDocument
        do {
            document = try XMLDocument(xmlString: body, options: [.nodeLoadExternalEntitiesNever])
        } catch {
            throw ToolError(message: "The SecureCRT file is damaged: \(error.localizedDescription)")
        }
        guard let sessions = document.rootElement().flatMap({ child($0, "Sessions") }) else {
            throw ToolError(message: "This SecureCRT file has no sessions. Tick “Sessions” when exporting.")
        }
        var hosts: [ImportedHost] = []
        var skipped: [SkippedImport] = []
        func walk(_ folder: XMLElement, _ path: [String]) {
            for key in folder.elements(forName: "key") {
                let name = key.attribute(forName: "name")?.stringValue ?? ""
                if path.isEmpty, name == "Default" { continue }
                guard child(key, "Hostname") != nil else { walk(key, path + [name]); continue }
                func value(_ name: String) -> String? {
                    child(key, name)?.stringValue.flatMap { $0.isEmpty ? nil : $0 }
                }
                let kind = value("Protocol Name") ?? "SSH2"
                guard let transport = ["SSH2": Transport.ssh, "SSH1": .ssh, "Telnet": .telnet][kind] else {
                    skipped.append(.init(name: name, reason: "“\(kind)” sessions are not supported"))
                    continue
                }
                var h = ImportedHost(label: name, address: value("Hostname") ?? "",
                                     port: value(transport == .telnet ? "Port" : "[\(kind)] Port").flatMap { Int($0) },
                                     username: value("Username"), transport: transport, groupPath: path)
                if let key = value("Identity Filename V2")?.components(separatedBy: "::").first { h.notes.append(ImportFile.keyNote(key)) }
                if let firewall = value("Firewall Name"), firewall != "None" {
                    h.notes.append("Firewall or jump host “\(firewall)” left out: set it in the host's settings")
                }
                if (key.children ?? []).contains(where: {
                    ($0 as? XMLElement)?.attribute(forName: "name")?.stringValue?.hasPrefix("Port Forward Table") == true && $0.childCount > 0
                }) { h.notes.append("Port forwards left out: add them under Port Forwarding") }
                hosts.append(h)
            }
        }
        walk(sessions, [])
        return ImportPreview(hosts: hosts, skipped: skipped)
    }

    private static func child(_ element: XMLElement, _ name: String) -> XMLElement? {
        element.children?.lazy.compactMap { $0 as? XMLElement }.first { $0.attribute(forName: "name")?.stringValue == name }
    }
}

private final class DepthCheck: NSObject, XMLParserDelegate {
    static let limit = 100
    var deepest = 0
    private var depth = 0

    func parser(_ parser: XMLParser, didStartElement name: String, namespaceURI: String?, qualifiedName: String?, attributes: [String: String]) {
        depth += 1
        deepest = max(deepest, depth)
        if depth > Self.limit { parser.abortParsing() }
    }

    func parser(_ parser: XMLParser, didEndElement name: String, namespaceURI: String?, qualifiedName: String?) { depth -= 1 }
}
