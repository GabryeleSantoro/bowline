import BowlineCore
import Foundation
import Testing

@Test func decodesVaultWithoutSnippets() throws {
    let json = #"{"version":1,"groups":[],"hosts":[{"id":"6F9619FF-8B86-D011-B42D-00C04FC964FF","label":"a","address":"a.com","tags":[],"settings":{"port":2222}}]}"#
    let v = try JSONDecoder().decode(VaultData.self, from: Data(json.utf8))
    #expect(v.snippets.isEmpty && v.snippetPackages.isEmpty)
}

@Test func snippetsRoundTrip() throws {
    let p = SnippetPackage(label: "deploy")
    let v = VaultData(snippets: [Snippet(label: "ls", text: "ls -la", packageID: p.id)], snippetPackages: [p])
    let back = try JSONDecoder().decode(VaultData.self, from: JSONEncoder().encode(v))
    #expect(back == v)
}

@Test func removePackageKeepsSnippets() {
    let p = SnippetPackage(label: "deploy")
    var v = VaultData(snippets: [Snippet(label: "ls", text: "ls", packageID: p.id)], snippetPackages: [p])
    v.removePackage(p.id)
    #expect(v.snippets.count == 1)
    #expect(v.snippets[0].packageID == nil)
    #expect(v.snippetPackages.isEmpty)
}

@Test func isSavableRejectsBlank() {
    #expect(!Snippet(label: "a", text: "  \n").isSavable)
    #expect(Snippet(label: "a", text: "ls").isSavable)
}

@Test func typedPaste() {
    #expect(Snippet(label: "a", text: "ls -la").typed(run: false) == "ls -la")
}

@Test func typedRun() {
    #expect(Snippet(label: "a", text: "ls -la").typed(run: true) == "ls -la\r")
}

@Test func typedRunNoDoubleEnter() {
    #expect(Snippet(label: "a", text: "ls\n").typed(run: true) == "ls\r")
}

@Test func typedMultiline() {
    #expect(Snippet(label: "a", text: "a\nb").typed(run: true) == "a\rb\r")
    #expect(Snippet(label: "a", text: "a\r\nb").typed(run: true) == "a\rb\r")
}
