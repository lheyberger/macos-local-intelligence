import Foundation
import Network
import FoundationModels

let rawAddress = "127.0.0.1"
let rawPort: UInt16 = 11435
let address = NWEndpoint.Host(rawAddress)
let port = NWEndpoint.Port(rawValue: rawPort)!

let logFile: FileHandle? = {
    let path = NSHomeDirectory() + "/.fm-shim/debug.log"
    FileManager.default.createFile(atPath: path, contents: nil)
    return FileHandle(forWritingAtPath: path)
}()

func logJSON(_ obj: [String: Any]) {
    guard let data = try? JSONSerialization.data(withJSONObject: obj),
          let line = String(data: data, encoding: .utf8) else { return }
    logFile?.write(Data((line + "\n").utf8))
}

// content field can be a plain string or an array of {type, text} parts.
func extractContent(from message: [String: Any]) -> String? {
    if let text = message["content"] as? String { return text.isEmpty ? nil : text }
    if let parts = message["content"] as? [[String: Any]] {
        let text = parts.compactMap { $0["text"] as? String }.joined()
        return text.isEmpty ? nil : text
    }
    return nil
}

// Splits an OpenAI-style messages array into (systemInstructions, userPrompt).
func parseMessages(from body: Data) -> (system: String?, user: String) {
    let obj = try? JSONSerialization.jsonObject(with: body) as? [String: Any]
    let messages = obj?["messages"] as? [[String: Any]] ?? []
    var system: String? = nil
    var turns: [String] = []
    for msg in messages {
        guard let content = extractContent(from: msg) else { continue }
        if (msg["role"] as? String) == "system" { system = content } else { turns.append(content) }
    }
    return (system, turns.joined(separator: "\n\n"))
}

// Calls the on-device model and returns (text, error if any).
func generate(system: String?, user: String) async -> Result<String, Error> {
    let session = system.map { LanguageModelSession(instructions: $0) } ?? LanguageModelSession()
    let opts = GenerationOptions(temperature: 0)
    do {
        let response = try await session.respond(to: user, options: opts)
        return .success(response.content)
    } catch {
        return .failure(error)
    }
}

func contentLength(from headers: String) -> Int? {
    for line in headers.split(separator: "\r\n") {
        let parts = line.split(separator: ":", maxSplits: 1)
        if parts.count == 2, parts[0].trimmingCharacters(in: .whitespaces).lowercased() == "content-length" {
            return Int(parts[1].trimmingCharacters(in: .whitespaces))
        }
    }
    return nil
}

func httpResponse(status: String, json: [String: Any]) -> Data {
    let body = (try? JSONSerialization.data(withJSONObject: json)) ?? Data("{}".utf8)
    var out = Data("HTTP/1.1 \(status)\r\nContent-Type: application/json\r\nContent-Length: \(body.count)\r\nConnection: close\r\n\r\n".utf8)
    out.append(body)
    return out
}

// @unchecked Sendable: each connection never accesses itself concurrently
// (read -> receive -> reply, strictly sequential), so there's no real shared
// mutable state across threads.
// Invariant: once reply() is scheduled, read() is never called again on this
// connection — preserve this if the flow is ever modified.
final class Conn: @unchecked Sendable {
    let c: NWConnection
    var buf = Data()
    var expectedTotal: Int?

    init(_ c: NWConnection) { self.c = c }
    func start() { c.start(queue: .global()); read() }

    func read() {
        // Strong capture of self: otherwise the connection gets deallocated
        // and never replies.
        c.receive(minimumIncompleteLength: 1, maximumLength: 65536) { data, _, done, err in
            if let data { self.buf.append(data) }

            // Once we've seen the header terminator, compute how many total
            // bytes we need (headers + declared body length).
            if self.expectedTotal == nil,
               let r = self.buf.range(of: Data("\r\n\r\n".utf8)) {
                let headers = String(data: self.buf.subdata(in: self.buf.startIndex..<r.lowerBound), encoding: .utf8) ?? ""
                let len = contentLength(from: headers) ?? 0
                self.expectedTotal = r.upperBound - self.buf.startIndex + len
            }

            // Only proceed once the full body has actually arrived.
            if let total = self.expectedTotal, self.buf.count >= total {
                let headerEnd = self.buf.range(of: Data("\r\n\r\n".utf8))!.upperBound
                let body = self.buf.subdata(in: headerEnd..<self.buf.endIndex)
                Task { await self.reply(body) }
                return
            }

            if err != nil || done { self.c.cancel(); return }
            self.read()
        }
    }

    func reply(_ body: Data) async {
        let obj = (try? JSONSerialization.jsonObject(with: body) as? [String: Any])
        let isStreaming = obj?["stream"] as? Bool ?? false
        let (system, user) = parseMessages(from: body)

        logJSON(["type": "request", "stream": isStreaming, "system": system ?? "", "user": user])

        switch await generate(system: system, user: user) {
        case .success(let text):
            logJSON(["type": "response", "text": text])
            if isStreaming {
                let id = "chatcmpl-local"
                let created = Int(Date().timeIntervalSince1970)

                let chunk1: [String: Any] = [
                    "id": id, "object": "chat.completion.chunk", "created": created,
                    "model": "local-intelligence",
                    "choices": [["index": 0, "delta": ["role": "assistant", "content": text], "finish_reason": NSNull()]]
                ]
                let chunk2: [String: Any] = [
                    "id": id, "object": "chat.completion.chunk", "created": created,
                    "model": "local-intelligence",
                    "choices": [["index": 0, "delta": [String: Any](), "finish_reason": "stop"]]
                ]
                let d1 = (try? JSONSerialization.data(withJSONObject: chunk1)).flatMap { String(data: $0, encoding: .utf8) } ?? "{}"
                let d2 = (try? JSONSerialization.data(withJSONObject: chunk2)).flatMap { String(data: $0, encoding: .utf8) } ?? "{}"

                let sseBody = Data("data: \(d1)\n\ndata: \(d2)\n\ndata: [DONE]\n\n".utf8)
                var out = Data("HTTP/1.1 200 OK\r\nContent-Type: text/event-stream\r\nCache-Control: no-cache\r\nConnection: close\r\nContent-Length: \(sseBody.count)\r\n\r\n".utf8)
                out.append(sseBody)
                c.send(content: out, completion: .contentProcessed { _ in self.c.cancel() })
            } else {
                let out = httpResponse(status: "200 OK", json: [
                    "id": "chatcmpl-local", "object": "chat.completion", "model": "local-intelligence",
                    "choices": [["index": 0, "message": ["role": "assistant", "content": text], "finish_reason": "stop"]]
                ])
                c.send(content: out, completion: .contentProcessed { _ in self.c.cancel() })
            }
        case .failure(let error):
            logJSON(["type": "error", "error": "\(error)"])
            let out = httpResponse(status: "500 Internal Server Error", json: [
                "error": ["message": "\(error)"]
            ])
            c.send(content: out, completion: .contentProcessed { _ in self.c.cancel() })
        }
    }
}

// Bind explicitly to loopback so this can't be reached from the LAN.
let params = NWParameters.tcp
params.requiredLocalEndpoint = NWEndpoint.hostPort(host: address, port: port)

let listener = try NWListener(using: params)
listener.newConnectionHandler = { Conn($0).start() }
listener.start(queue: .global())
print("LLM local → http://\(rawAddress):\(rawPort)/v1")
dispatchMain()
