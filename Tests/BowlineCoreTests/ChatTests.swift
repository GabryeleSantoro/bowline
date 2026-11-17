import Foundation
import Testing
@testable import BowlineCore

private func feedAll(_ lines: [String]) throws -> [ChatEvent] {
    var d = SSEDecoder()
    return try lines.flatMap { try d.feed(line: $0) }
}

private func chunk(_ delta: String, finish: String = "null") -> String {
    #"data: {"choices":[{"index":0,"delta":\#(delta),"finish_reason":\#(finish)}]}"#
}

@Test func decodesTextDeltas() throws {
    let events = try feedAll([
        chunk(#"{"role":"assistant","content":"Hel"}"#),
        "",
        chunk(#"{"content":"lo"}"#),
        chunk("{}", finish: #""stop""#),
        "data: [DONE]",
    ])
    #expect(events == [.text("Hel"), .text("lo")])
}

@Test func assemblesToolCallFromFragments() throws {
    let events = try feedAll([
        chunk(#"{"tool_calls":[{"index":0,"id":"call_1","type":"function","function":{"name":"run_command","arguments":""}}]}"#),
        chunk(#"{"tool_calls":[{"index":0,"function":{"arguments":"{\"comm"}}]}"#),
        chunk(#"{"tool_calls":[{"index":0,"function":{"arguments":"and\":\"ls"}}]}"#),
        chunk(#"{"tool_calls":[{"index":0,"function":{"arguments":" -l\"}"}}]}"#),
        chunk("{}", finish: #""tool_calls""#),
    ])
    let call = ToolCall(id: "call_1", name: "run_command", arguments: #"{"command":"ls -l"}"#)
    #expect(events == [.toolCalls([call])])
    #expect(call.command == "ls -l")
}

@Test func emitsToolCallsOnDone() throws {
    let events = try feedAll([
        chunk(#"{"tool_calls":[{"index":0,"id":"a","function":{"name":"run_command","arguments":"{}"}}]}"#),
        "data: [DONE]",
        "data: [DONE]",
    ])
    #expect(events == [.toolCalls([ToolCall(id: "a", name: "run_command", arguments: "{}")])])
}

@Test func emitsToolCallsOnceWhenFinishStopThenDone() throws {
    let events = try feedAll([
        chunk(#"{"tool_calls":[{"index":0,"id":"a","function":{"name":"run_command","arguments":"{}"}}]}"#),
        chunk("{}", finish: #""stop""#),
        "data: [DONE]",
    ])
    #expect(events.count == 1)
}

@Test func ignoresKeepAliveComments() throws {
    #expect(try feedAll([": OPENROUTER PROCESSING", "", chunk(#"{"content":"x"}"#)]) == [.text("x")])
}

@Test func throwsOnErrorPayload() {
    var d = SSEDecoder()
    #expect(throws: ChatError.api("rate limited")) {
        try d.feed(line: #"data: {"error":{"message":"rate limited","code":429}}"#)
    }
}

@Test func toolCallCommandParsing() {
    #expect(ToolCall(id: "1", name: "run_command", arguments: #"{"command":"pwd"}"#).command == "pwd")
    #expect(ToolCall(id: "1", name: "run_command", arguments: #"{"command":"pw"#).command == nil)
    #expect(ToolCall(id: "1", name: "run_command", arguments: #"{"cmd":"pwd"}"#).command == nil)
    #expect(ToolCall(id: "1", name: "run_command", arguments: "").command == nil)
}

// MARK: Provider quirks

@Test func toleratesProviderQuirks() throws {
    let events = try feedAll([
        ": OPENROUTER PROCESSING",
        // no space after "data:", null content, blank reasoning
        #"data:{"choices":[{"delta":{"role":"assistant","content":null,"reasoning":""},"finish_reason":null}]}"#,
        chunk(#"{"content":"","reasoning":""}"#),
        // id and name repeated on later fragments; must not double up
        chunk(#"{"tool_calls":[{"index":0,"id":"c","function":{"name":"run_command","arguments":"{\"command\":"}}]}"#),
        chunk(#"{"tool_calls":[{"index":0,"id":"c","function":{"name":"run_command","arguments":"\"id\"}"}}]}"#),
        // second call, complete in one chunk
        chunk(#"{"tool_calls":[{"index":1,"id":"d","function":{"name":"run_command","arguments":"{\"command\":\"pwd\"}"}}]}"#),
        chunk("{}", finish: #""stop""#),
        // usage-only final chunk with empty choices
        #"data: {"choices":[],"usage":{"prompt_tokens":1,"completion_tokens":2}}"#,
        "data: [DONE]",
    ])
    #expect(events == [.toolCalls([
        ToolCall(id: "c", name: "run_command", arguments: #"{"command":"id"}"#),
        ToolCall(id: "d", name: "run_command", arguments: #"{"command":"pwd"}"#),
    ])])
}

@Test func zeroArgumentToolCallHasNoCommand() throws {
    let events = try feedAll([
        chunk(#"{"tool_calls":[{"index":0,"id":"z","function":{"name":"run_command"}}]}"#),
        chunk("{}", finish: #""tool_calls""#),
    ])
    guard case .toolCalls(let calls) = events.first else { Issue.record("no tool calls"); return }
    #expect(calls[0].arguments == "")
    #expect(calls[0].command == nil)
}

@Test func ignoresUnparseableDataLines() throws {
    #expect(try feedAll(["data: not json", "event: ping", "data:"]).isEmpty)
}

// MARK: Fix round 1

@Test func unindexedCallsInSeparateChunksStaySeparate() throws {
    let events = try feedAll([
        chunk(#"{"tool_calls":[{"id":"a","function":{"name":"run_command","arguments":"{\"command\":\"ls\"}"}}]}"#),
        chunk(#"{"tool_calls":[{"id":"b","function":{"name":"run_command","arguments":"{\"command\":\"pwd\"}"}}]}"#),
        chunk("{}", finish: #""tool_calls""#),
    ])
    #expect(events == [.toolCalls([
        ToolCall(id: "a", name: "run_command", arguments: #"{"command":"ls"}"#),
        ToolCall(id: "b", name: "run_command", arguments: #"{"command":"pwd"}"#),
    ])])
}

@Test func indexZeroWithDifferentIdsAreSeparateCalls() throws {
    let events = try feedAll([
        chunk(#"{"tool_calls":[{"index":0,"id":"a","function":{"name":"run_command","arguments":"{\"command\":\"ls\"}"}}]}"#),
        chunk(#"{"tool_calls":[{"index":0,"id":"b","function":{"name":"run_command","arguments":"{\"command\":\"pwd\"}"}}]}"#),
        "data: [DONE]",
    ])
    guard case .toolCalls(let calls) = events.first else { Issue.record("no calls"); return }
    #expect(calls.map(\.command) == ["ls", "pwd"])
}

@Test func repeatedIdOnEveryChunkIsOneCall() throws {
    let events = try feedAll([
        chunk(#"{"tool_calls":[{"id":"a","function":{"name":"run_command","arguments":"{\"command\":"}}]}"#),
        chunk(#"{"tool_calls":[{"id":"a","function":{"arguments":"\"ls\"}"}}]}"#),
        "data: [DONE]",
    ])
    #expect(events == [.toolCalls([ToolCall(id: "a", name: "run_command", arguments: #"{"command":"ls"}"#)])])
}

@Test func finishedFlagTracksCompletion() throws {
    var d = SSEDecoder()
    _ = try d.feed(line: chunk(#"{"content":"x"}"#))
    #expect(!d.finished)
    _ = try d.feed(line: chunk("{}", finish: #""stop""#))
    #expect(d.finished)
    var e = SSEDecoder()
    _ = try e.feed(line: "data: [DONE]")
    #expect(e.finished)
}

@Test func nullErrorDoesNotAbort() throws {
    #expect(try feedAll([#"data: {"error":null,"choices":[{"delta":{"content":"x"}}]}"#]) == [.text("x")])
}

@Test func stringErrorPayloadThrows() {
    var d = SSEDecoder()
    #expect(throws: ChatError.api("boom")) { try d.feed(line: #"data: {"error":"boom"}"#) }
}

@Test func doneWithTrailingCRIsRecognised() throws {
    var d = SSEDecoder()
    _ = try d.feed(line: "data: [DONE]\r")
    #expect(d.finished)
}

@Test func lineSplitterCutsOnlyAtLF() throws {
    let sse = "data: {\"choices\":[{\"delta\":{\"content\":\"a\u{2028}b\u{2029}c\u{85}d\"}}]}\r\n\ndata: [DONE]"
    var splitter = SSELineSplitter()
    var lines = Data(sse.utf8).compactMap { splitter.feed($0) }
    if let last = splitter.finish() { lines.append(last) }
    #expect(lines.count == 3 && lines[1].isEmpty && lines[2] == "data: [DONE]")
    #expect(try feedAll(lines) == [.text("a\u{2028}b\u{2029}c\u{85}d")])
    #expect(splitter.finish() == nil)
}

@Test func nonStringCommandIsNil() {
    #expect(ToolCall(id: "1", name: "run_command", arguments: #"{"command":5}"#).command == nil)
}

// MARK: Request body

private func decodeBody(_ messages: [ChatMessage]) throws -> [String: Any] {
    let data = ChatRequest.body(model: "m", messages: messages)
    return try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
}

@Test func requestBodyWithoutToolsOmitsThem() throws {
    let data = ChatRequest.body(model: "m", messages: [ChatMessage(role: .user, content: "hi")], withTools: false)
    let json = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
    #expect(json["tools"] == nil)
    #expect(json["stream"] as? Bool == true)
}

@Test func requestBodyContainsToolAndStream() throws {
    let json = try decodeBody([ChatMessage(role: .user, content: "hi")])
    #expect(json["stream"] as? Bool == true)
    #expect(json["model"] as? String == "m")
    let tools = try #require(json["tools"] as? [[String: Any]])
    #expect(tools.count == 1)
    #expect(tools[0]["type"] as? String == "function")
    let fn = try #require(tools[0]["function"] as? [String: Any])
    #expect(fn["name"] as? String == "run_command")
    let params = try #require(fn["parameters"] as? [String: Any])
    #expect(params["required"] as? [String] == ["command"])
}

@Test func requestBodyEncodesToolResultMessage() throws {
    let json = try decodeBody([
        ChatMessage(role: .assistant, content: nil,
                    toolCalls: [ToolCall(id: "c1", name: "run_command", arguments: #"{"command":"ls"}"#)]),
        ChatMessage(role: .tool, content: "out", toolCallID: "c1"),
    ])
    let msgs = try #require(json["messages"] as? [[String: Any]])
    #expect(msgs[0]["role"] as? String == "assistant")
    #expect(msgs[0]["content"] is NSNull)
    let calls = try #require(msgs[0]["tool_calls"] as? [[String: Any]])
    #expect(calls[0]["id"] as? String == "c1")
    #expect(calls[0]["type"] as? String == "function")
    let fn = try #require(calls[0]["function"] as? [String: Any])
    #expect(fn["name"] as? String == "run_command")
    #expect(fn["arguments"] as? String == #"{"command":"ls"}"#)
    #expect(msgs[1]["role"] as? String == "tool")
    #expect(msgs[1]["tool_call_id"] as? String == "c1")
    #expect(msgs[1]["content"] as? String == "out")
    #expect(msgs[1]["tool_calls"] == nil)
}
