import Foundation

package struct KeyAllowance: Decodable, Equatable, Sendable {
    let limit: Double?
    package let limit_remaining: Double?
    let limit_reset: String?

    package var summary: String {
        guard let limit else { return "No spending limit set for this key" }
        let cadence = limit_reset.map { " " + $0 } ?? ""
        let remaining = limit_remaining.map { String(format: " · $%.2f remaining", $0) } ?? ""
        return String(format: "$%.2f", limit) + cadence + " limit" + remaining
    }
}

enum SetupError: String, LocalizedError {
    case invalid = "OpenRouter rejected this key. Copy a valid personal key and try again."
    case expired = "This key has expired. Create a new key in OpenRouter."
    case management = "Use a personal inference key instead of a management key."
    case offline = "Can’t reach OpenRouter. Check your connection and retry."
    case busy = "OpenRouter is rate limiting requests. Wait a moment and retry."
    case unavailable = "OpenRouter is unavailable. Try again shortly."
    case malformed = "OpenRouter returned an unexpected response. Please retry."
    case saving = "Unable to save the key. Unlock your login Keychain and retry."
    var errorDescription: String? { rawValue }
}

struct SetupCatalog: Sendable {
    var actions: [String: String]
    var chat: [String: String]

    static func parse(_ data: Data, output: String) throws -> [String: String] {
        struct Architecture: Decodable {
            let input_modalities: [String]
            let output_modalities: [String]
        }
        struct Model: Decodable {
            let id: String
            let name: String
            let architecture: Architecture?
        }
        struct Payload: Decodable { let data: [Model] }
        let rows = try JSONDecoder().decode(Payload.self, from: data).data
        var result = [String: String]()
        for model in rows {
            guard let arch = model.architecture, arch.input_modalities.contains("text"),
                  arch.output_modalities.contains(output),
                  arch.input_modalities.contains("image") else { continue }
            result[model.id] = model.name
        }
        return result
    }
}

// Credentials never follow redirects, enter a shared URL cache or accompany catalog reads.
private final class SetupSessionDelegate: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest) async -> URLRequest? { nil }
}

enum SetupAPI {
    private static let session = URLSession(configuration: .ephemeral,
                                            delegate: SetupSessionDelegate(), delegateQueue: nil)
    private static func get(_ path: String, key: String? = nil) async throws -> Data {
        var request = URLRequest(url: URL(string: "https://openrouter.ai/api/v1/" + path)!,
                                 cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 18)
        if let key { request.setValue("Bearer " + key, forHTTPHeaderField: "Authorization") }
        let (data, response) = try await session.data(for: request)
        switch (response as? HTTPURLResponse)?.statusCode {
        case 200: return data
        case 401, 403:
            if key == nil { throw SetupError.unavailable }
            struct Failure: Decodable {
                struct Detail: Decodable { let message: String }
                let error: Detail
            }
            let message = try? JSONDecoder().decode(Failure.self, from: data).error.message
            throw message?.localizedCaseInsensitiveContains("expired") == true
                ? SetupError.expired : SetupError.invalid
        case 429: throw SetupError.busy
        default: throw SetupError.unavailable
        }
    }

    static func parseKey(_ data: Data) throws -> KeyAllowance {
        struct Details: Decodable {
            let is_management_key: Bool
            let is_provisioning_key: Bool?
            let expires_at: String?
            let usage: Double
        }
        struct Payload<T: Decodable>: Decodable { let data: T }
        let decoder = JSONDecoder()
        let info = try decoder.decode(Payload<Details>.self, from: data).data
        guard !info.is_management_key, info.is_provisioning_key != true else { throw SetupError.management }
        if let date = info.expires_at {
            let iso = ISO8601DateFormatter()
            let normal = iso.date(from: date)
            iso.formatOptions.insert(.withFractionalSeconds)
            guard let expiry = normal ?? iso.date(from: date) else { throw SetupError.malformed }
            if expiry <= Date() { throw SetupError.expired }
        }
        return try decoder.decode(Payload<KeyAllowance>.self, from: data).data
    }

    static func verify(_ key: String) async throws -> KeyAllowance {
        try parseKey(await get("key", key: key))
    }

    static func catalog() async throws -> SetupCatalog {
        async let decisions = get("models?output_modalities=decisions")
        async let text = get("models")
        return try await SetupCatalog(actions: SetupCatalog.parse(decisions, output: "decisions"),
                                      chat: SetupCatalog.parse(text, output: "text"))
    }
}
