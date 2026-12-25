import Foundation

struct TokenCount {
    var tokens = 0
    var estimated = false

    mutating func add(_ other: TokenCount) {
        tokens += other.tokens
        estimated = estimated || other.estimated
    }
}

struct StreamParser {
    private var usage: Int?
    private var bytes = 0
    private var finished = false

    // OpenAI chat streams emit one JSON object per data line, including
    // a possible usage-only chunk after finish_reason and before [DONE].
    mutating func consume(_ line: String) throws -> Bool {
        guard line.hasPrefix("data:") else { return false }
        let value = line.dropFirst(5).trimmingCharacters(in: .whitespacesAndNewlines)
        if value == "[DONE]" {
            finished = true
            return true
        }
        guard let object = try? JSONSerialization.jsonObject(with: Data(value.utf8)) as? Object,
              object["error"] == nil || object["error"] is NSNull else { throw Failure("Invalid stream or server error") }
        if let count = (object["usage"] as? Object)?["completion_tokens"] as? Int,
           (1...100_000_000).contains(count) { usage = count }
        for choice in object["choices"] as? [Object] ?? [] {
            if choice["finish_reason"] is String { finished = true }
            if let delta = choice["delta"] as? Object {
                for key in ["content", "reasoning_content", "reasoning"] {
                    bytes += (delta[key] as? String)?.utf8.count ?? 0
                }
            }
        }
        return false
    }

    func result() throws -> TokenCount {
        guard finished else { throw Failure("Incomplete stream or no completion tokens") }
        if let usage { return TokenCount(tokens: usage) }
        guard bytes > 0 else { throw Failure("Incomplete stream or no completion tokens") }
        return TokenCount(tokens: (bytes + 3) / 4, estimated: true)
    }
}

let prompts = [
    "Explain step by step how a solar panel converts sunlight into electricity. Write 400 words.",
    "Describe the water cycle in detail for a high school science class. Write 400 words."
]

extension Endpoint {
    func stream(model: String, prompt: String, warmup: Bool = false, includeUsage: Bool = true) async throws -> TokenCount {
        var request = URLRequest(url: api.appendingPathComponent("chat/completions"), timeoutInterval: 120)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("text/event-stream", forHTTPHeaderField: "Accept")
        var body: Object = ["model": model, "messages": [["role": "user", "content": prompt]],
                            "stream": true, "temperature": 0, "max_tokens": warmup ? 16 : 400]
        if includeUsage { body["stream_options"] = ["include_usage": true] }
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        let (bytes, response) = try await Self.session.bytes(for: request)
        let code = (response as? HTTPURLResponse)?.statusCode ?? -1
        guard code == 200 else {
            bytes.task.cancel()
            if includeUsage && [400,422].contains(code) {
                return try await stream(model: model, prompt: prompt, warmup: warmup, includeUsage: false)
            }
            throw Failure("Chat request failed (HTTP \(code))")
        }
        var parser = StreamParser()
        for try await line in bytes.lines {
            if try parser.consume(line) { break }
        }
        return try parser.result()
    }
}
