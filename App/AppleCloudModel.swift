import Foundation
import MachO
#if canImport(FoundationModels)
import FoundationModels
#endif

/// Apple's model on Private Cloud Compute as a chat model: no account and no key, with a daily allowance per person.
/// The engine's `apple-cloud.cjs` sends each request over the command pipe, already cut to fit the model's window;
/// here it is put to the system, and the text, the tool calls and the token counts go back.
enum AppleCloudModel {
    struct Request: Decodable, Sendable {
        struct Part: Decodable, Sendable { var text: String?; var image: String? }
        struct Call: Decodable, Sendable { let id: String; let name: String; let arguments: String }
        struct Message: Decodable, Sendable {
            let role: String
            var parts: [Part]?
            var calls: [Call]?
            /// A tool's result: the call it answers and the tool's name.
            var id: String?
            var name: String?
        }
        struct Tool: Decodable, Sendable {
            let name: String
            var description: String?
            var parameters: Schema
        }
        /// The part of JSON Schema that the engine's tools use.
        final class Schema: Decodable, Sendable {
            let type: String?
            let description: String?
            let properties: [String: Schema]?
            let required: [String]?
            let items: Schema?
            let choices: [String]?
            private enum CodingKeys: String, CodingKey { case type, description, properties, required, items, choices = "enum" }
        }
        let appleCloudRequest: UUID
        let messages: [Message]
        let tools: [Tool]
        let maxTokens: Int
    }
    struct Cancel: Decodable { let appleCloudCancel: UUID }

    /// One line back to the engine.
    struct Reply: Encodable, Sendable {
        struct Call: Encodable, Sendable { let name: String; let arguments: String }
        struct Usage: Encodable, Sendable { let input: Int; let cached: Int; let output: Int }
        let appleCloudReply: String
        var text: String?
        var done: Bool?
        var calls: [Call]?
        var usage: Usage?
        /// A failure code, one of `failures` in the engine's prompts/apple-cloud.cjs.
        var error: String?
    }

    enum State { case ready, notNow, never }

    /// Whether this device can ask the model. Without the entitlement in the app's signature the system reports the
    /// model as available and then ends the app at the first request, so the signature is read first.
    static var state: State {
        #if canImport(FoundationModels)
        guard #available(iOS 27.0, *), entitled else { return .never }
        switch PrivateCloudComputeLanguageModel().availability {
        case .available: return .ready
        case .unavailable(.deviceNotEligible): return .never
        case .unavailable: return .notNow
        }
        #else
        return .never
        #endif
    }

    private static let entitled = signature(mentions: "com.apple.developer.private-cloud-compute")

    /// Looks for a key in the entitlements of the running executable's code signature.
    private static func signature(mentions key: String) -> Bool {
        guard let path = Bundle.main.executablePath, let file = FileHandle(forReadingAtPath: path) else { return false }
        defer { try? file.close() }
        guard let head = try? file.read(upToCount: MemoryLayout<mach_header_64>.size), head.count == MemoryLayout<mach_header_64>.size else { return false }
        let header = head.withUnsafeBytes { $0.loadUnaligned(as: mach_header_64.self) }
        guard header.magic == MH_MAGIC_64, let commands = try? file.read(upToCount: Int(header.sizeofcmds)), commands.count == Int(header.sizeofcmds) else { return false }
        return commands.withUnsafeBytes { bytes in
            var at = 0
            for _ in 0..<header.ncmds {
                guard at + MemoryLayout<load_command>.size <= bytes.count else { return false }
                let command = bytes.loadUnaligned(fromByteOffset: at, as: load_command.self)
                guard command.cmdsize >= 8 else { return false }
                if command.cmd == UInt32(LC_CODE_SIGNATURE), at + MemoryLayout<linkedit_data_command>.size <= bytes.count {
                    let part = bytes.loadUnaligned(fromByteOffset: at, as: linkedit_data_command.self)
                    guard (try? file.seek(toOffset: UInt64(part.dataoff))) != nil, let blob = try? file.read(upToCount: Int(part.datasize)) else { return false }
                    return blob.range(of: Data(key.utf8)) != nil
                }
                at += Int(command.cmdsize)
            }
            return false
        }
    }

    /// Opens the system's own page for a larger daily allowance, where it offers one.
    @MainActor static var raiseLimit: (() -> Void)? {
        #if canImport(FoundationModels)
        guard #available(iOS 27.0, *), state == .ready,
              let suggestion = PrivateCloudComputeLanguageModel().quotaUsage.limitIncreaseSuggestion else { return nil }
        return { suggestion.show() }
        #else
        return nil
        #endif
    }

    /// Answers one request, handing each line to `send` as it comes.
    static func answer(_ request: Request, send: @Sendable (Reply) async throws -> Void) async throws {
        let id = request.appleCloudRequest.uuidString.lowercased()
        #if canImport(FoundationModels)
        guard #available(iOS 27.0, *), state == .ready else {
            return try await send(Reply(appleCloudReply: id, error: "APPLE_CLOUD_UNAVAILABLE"))
        }
        let begin = ContinuousClock.now
        do {
            let end = try await converse(PrivateCloudComputeLanguageModel(), request) { try await send(Reply(appleCloudReply: id, text: $0)) }
            Log.engine.notice("apple cloud answered in \(AppleModel.seconds(since: begin), privacy: .public) s, \(end.usage.input, privacy: .public) tokens in, \(end.usage.output, privacy: .public) out, \(end.calls.count, privacy: .public) calls")
            try await send(Reply(appleCloudReply: id, done: true, calls: end.calls, usage: end.usage))
        } catch {
            try Task.checkCancellation()
            let code = failureCode(error)
            Log.engine.error("apple cloud failed: \(code, privacy: .public) \(String(describing: type(of: error)), privacy: .public)")
            try await send(Reply(appleCloudReply: id, error: code))
        }
        #else
        try await send(Reply(appleCloudReply: id, error: "APPLE_CLOUD_UNAVAILABLE"))
        #endif
    }
}

#if canImport(FoundationModels)
@available(iOS 27.0, *)
extension AppleCloudModel {
    /// A session writes its own transcript and runs the tools itself, while the engine keeps the conversation and
    /// runs the tools. So the session is given this model, which passes the engine's transcript on to the real one.
    struct Relay<Base: LanguageModel>: LanguageModel {
        let base: Base
        let request: LanguageModelExecutorGenerationRequest
        var capabilities: LanguageModelCapabilities { base.capabilities }
        var executorConfiguration: Base.Executor.Configuration { base.executorConfiguration }

        struct Executor: LanguageModelExecutor {
            typealias Model = Relay<Base>
            let inner: Base.Executor
            init(configuration: Base.Executor.Configuration) throws { inner = try Base.Executor(configuration: configuration) }
            nonisolated(nonsending) func respond(to _: LanguageModelExecutorGenerationRequest, model: Model,
                                                 streamingInto channel: LanguageModelExecutorGenerationChannel) async throws {
                try await inner.respond(to: model.request, model: model.base, streamingInto: channel)
            }
        }
    }

    /// Ends the session's turn at the tool calls: the engine runs them.
    private struct HandedOver: Error {}
    private struct HandOver: Tool {
        let name: String
        let description: String
        let parameters: GenerationSchema
        func call(arguments: GeneratedContent) async throws -> String { throw HandedOver() }
    }

    static func converse<Base: LanguageModel>(_ base: Base, _ request: Request,
                                              text: (String) async throws -> Void) async throws -> (calls: [Reply.Call], usage: Reply.Usage) {
        let tools = try request.tools.map { tool in
            HandOver(name: tool.name, description: tool.description ?? "", parameters: try schema(tool))
        }
        let definitions = tools.map { Transcript.ToolDefinition(tool: $0) }
        let relayed = LanguageModelExecutorGenerationRequest(
            id: UUID(), transcript: transcript(request, tools: definitions), enabledTools: definitions,
            generationOptions: GenerationOptions(maximumResponseTokens: request.maxTokens), contextOptions: ContextOptions(), metadata: [:])
        let session = LanguageModelSession(model: Relay(base: base, request: relayed), tools: tools)
        session.transcriptErrorHandlingPolicy = .preserveTranscript
        var said = ""
        do {
            for try await part in session.streamResponse(to: "-") {
                let now = part.content
                guard now.count > said.count, now.hasPrefix(said) else { continue }
                try await text(String(now.dropFirst(said.count)))
                said = now
            }
        } catch let error as LanguageModelSession.ToolCallError where error.underlyingError is HandedOver {}
        try Task.checkCancellation()
        let calls = session.transcript.flatMap { entry -> [Reply.Call] in
            guard case .toolCalls(let calls) = entry else { return [] }
            return calls.map { Reply.Call(name: $0.toolName, arguments: $0.arguments.jsonString) }
        }
        let usage = session.usage
        return (calls, Reply.Usage(input: usage.input.totalTokenCount, cached: usage.input.cachedTokenCount, output: usage.output.totalTokenCount))
    }

    /// Built piece by piece: reading JSON Schema into a `GenerationSchema` works on some system versions only
    /// (27.0.1 refuses what 27.2 reads).
    static func schema(_ tool: Request.Tool) throws -> GenerationSchema {
        func build(_ schema: Request.Schema, _ name: String) -> DynamicGenerationSchema {
            if let choices = schema.choices, !choices.isEmpty {
                return DynamicGenerationSchema(name: name, description: schema.description, anyOf: choices)
            }
            switch schema.type {
            case "object":
                let required = Set(schema.required ?? [])
                return DynamicGenerationSchema(name: name, description: schema.description, properties: (schema.properties ?? [:]).sorted { $0.key < $1.key }.map { key, value in
                    .init(name: key, description: value.description, schema: build(value, name + "_" + key), isOptional: !required.contains(key))
                })
            case "array": return DynamicGenerationSchema(arrayOf: schema.items.map { build($0, name + "_item") } ?? DynamicGenerationSchema(type: String.self))
            case "integer": return DynamicGenerationSchema(type: Int.self)
            case "number": return DynamicGenerationSchema(type: Double.self)
            case "boolean": return DynamicGenerationSchema(type: Bool.self)
            default: return DynamicGenerationSchema(type: String.self)
            }
        }
        return try GenerationSchema(root: build(tool.parameters, tool.name), dependencies: [])
    }

    static func transcript(_ request: Request, tools: [Transcript.ToolDefinition]) -> Transcript {
        var entries: [Transcript.Entry] = []
        for message in request.messages {
            let segments = (message.parts ?? []).compactMap { part -> Transcript.Segment? in
                if let text = part.text { return .text(.init(content: text)) }
                return part.image.map { .attachment(.init(content: .image(.init(imageURL: URL(filePath: $0))))) }
            }
            switch message.role {
            case "system": entries.append(.instructions(.init(segments: segments, toolDefinitions: entries.isEmpty ? tools : [])))
            case "assistant":
                if !segments.isEmpty { entries.append(.response(.init(assetIDs: [], segments: segments))) }
                let calls = (message.calls ?? []).map { call in
                    Transcript.ToolCall(id: call.id, toolName: call.name,
                                        arguments: (try? GeneratedContent(json: call.arguments)) ?? GeneratedContent(properties: [:]))
                }
                if !calls.isEmpty { entries.append(.toolCalls(.init(calls))) }
            case "tool": entries.append(.toolOutput(.init(id: message.id ?? "", toolName: message.name ?? "", segments: segments)))
            default: entries.append(.prompt(.init(segments: segments)))
            }
        }
        return Transcript(entries: entries)
    }

    static func failureCode(_ error: Error) -> String {
        switch error {
        case let error as PrivateCloudComputeLanguageModel.Error:
            switch error {
            case .quotaLimitReached: return "APPLE_CLOUD_QUOTA"
            case .networkFailure: return "TRANSPORT"
            case .serviceUnavailable: return "SERVER"
            @unknown default: return "SERVER"
            }
        case let error as LanguageModelError:
            switch error {
            case .contextSizeExceeded: return "CONTEXT_WINDOW_EXCEEDED"
            case .rateLimited: return "RATE_LIMIT"
            case .guardrailViolation, .refusal, .unsupportedLanguageOrLocale: return "CONTENT_REFUSED"
            case .timeout: return "TIMEOUT"
            default: return "APPLE_CLOUD_FAILED"
            }
        case is URLError: return "TRANSPORT"
        default: return "APPLE_CLOUD_FAILED"
        }
    }
}
#endif

// MARK: - The route in the engine

/// Keeps the route `apple-cloud` in the engine's model list while this device can ask the model.
@MainActor
enum AppleCloudChannel {
    nonisolated static let route = "apple-cloud"
    nonisolated static let model = "apple-cloud"
    nonisolated static var modelName: String { String(localized: "Apple 云端模型") }
    private nonisolated static let keyRef = "APPLE_CLOUD"
    private static let namespace = "llm-pi-ai"

    /// Set when the person picks it in the first-run setup; the next sync makes it the default model.
    static var pendingActivation: Bool {
        get { UserDefaults.standard.bool(forKey: "appleCloudPendingActivation") }
        set { UserDefaults.standard.set(newValue, forKey: "appleCloudPendingActivation") }
    }

    /// It became the default because nothing else was set up (Conversation.settleAppleCloud).
    static var automatic: Bool {
        get { UserDefaults.standard.bool(forKey: "appleCloudAutomatic") }
        set { UserDefaults.standard.set(newValue, forKey: "appleCloudAutomatic") }
    }

    nonisolated static func owns(route id: String, profile: Object?) -> Bool {
        id == route && profile?["apiKeyEnv"] as? String == keyRef
    }

    /// The engine's listener answers for this route, so the address and the key are never used; the engine only
    /// lists a route that has them. The window is what its compaction needs to leave the history alone:
    /// `apple-cloud.cjs` cuts it to the model's own 32K.
    static var profile: Object {
        ["displayName": "Apple", "api": "openai-completions", "baseURL": "http://127.0.0.1:9/v1", "apiKeyEnv": keyRef,
         "models": [["id": model, "name": "Apple", "contextWindow": 262_144, "maxTokens": 4096, "input": ["text", "image"]] as Object]]
    }

    /// True when the routes changed.
    static func sync(to host: Harness, described cached: Object? = nil) async throws -> Bool {
        let described: Object
        if let cached { described = cached } else { described = try await host.rpc("settings/describe", args: [:]) }
        guard described["writable"] as? Bool == true,
              let section = (described["namespaces"] as? [Object])?.first(where: { $0["ns"] as? String == namespace }),
              let revision = section["revision"] as? Int else { return false }
        let current = ((section["value"] as? Object)?["providers"] as? Object)?[route] as? Object
        let op: Object
        switch AppleCloudModel.state {
        case .ready:
            let desired = profile
            if let current, desired.allSatisfy({ field, value in (current[field] as? NSObject)?.isEqual(value) == true }) { return false }
            _ = try await host.rpcValue("credentials/set", args: ["ref": keyRef, "value": "system"])
            op = ["op": "set", "path": ["providers", route], "value": desired]
        // Not ready for a while (the system is still setting up): a route that is there stays, and says so when used.
        case .notNow: return false
        case .never:
            guard owns(route: route, profile: current) else { return false }
            op = ["op": "unset", "path": ["providers", route]]
        }
        _ = try await host.rpcValue("settings/mutate", args: ["ns": namespace, "expectedRevision": revision, "ops": [op]])
        return true
    }
}
