import Foundation

/// Talks to the Moonlit server, which holds the Claude API key and streams readings back.
/// The app never sees an Anthropic key.
struct ReadingClient {
    /// Default server: the deployed Moonlit server on Railway.
    static let defaultServerURL = "https://moonlit-server-production.up.railway.app"
    /// A server running on this Mac (`npm run dev`); the simulator reaches it directly.
    static let localServerURL = "http://localhost:8787"
    /// Optional shared key; must match MOONLIT_APP_KEY on the server if that is set.
    static let appKey = ""

    struct Turn: Encodable { let role: String; let content: String }

    private struct Body: Encodable {
        let psychicId: String
        let userName: String
        let sign: String?
        let messages: [Turn]
        let memory: [String]
        let mood: String?
        let draw: DrawRequest?
    }

    /// `{"type":"cards", …}`: the cards turned for this question, sent before the reply.
    private struct CardsEvent: Decodable {
        struct Spread: Decodable { let id: String; let name: String; let positions: [String] }
        let token: String
        let deck: String
        let spread: Spread
        let cards: [DrawnCard]
        let note: String

        var cardSpread: CardSpread {
            CardSpread(token: token, deck: deck, kind: spread.id, name: spread.name, positions: spread.positions, cards: cards)
        }
    }

    struct ServerError: LocalizedError {
        let message: String
        /// The server's short name for the problem, e.g. "signed_out", when it gave one.
        var code: String? = nil
        var errorDescription: String? { message }
    }

    let baseURL: URL
    let deviceID: String
    /// Set when signed in: sent with every request, so the server knows whose account it is.
    var sessionToken: String? = nil

    func health() async -> Bool {
        var request = URLRequest(url: baseURL.appendingPathComponent("health"))
        request.timeoutInterval = 6
        guard let (_, response) = try? await URLSession.shared.data(for: request) else { return false }
        return (response as? HTTPURLResponse)?.statusCode == 200
    }

    /// Streams a reply. With `draw`, the server draws the cards first and calls `onCards` with them and the
    /// note it gave the psychic (keep it with the question, so later turns remember the cards).
    func stream(psychicID: String, userName: String, sign: String?, turns: [Turn], memory: [String] = [], mood: String? = nil,
                draw: DrawRequest? = nil,
                onCards: @escaping @MainActor (CardSpread, String) -> Void = { _, _ in },
                onText: @escaping @MainActor (String) -> Void) async throws {
        var request = URLRequest(url: baseURL.appendingPathComponent("v1/reading"))
        request.httpMethod = "POST"
        request.timeoutInterval = 120
        request.setValue("application/json", forHTTPHeaderField: "content-type")
        request.setValue(deviceID, forHTTPHeaderField: "x-device-id")
        if !Self.appKey.isEmpty { request.setValue(Self.appKey, forHTTPHeaderField: "x-moonlit-key") }
        if let sessionToken { request.setValue("Bearer \(sessionToken)", forHTTPHeaderField: "authorization") }
        request.httpBody = try JSONEncoder().encode(Body(psychicId: psychicID, userName: userName, sign: sign, messages: turns, memory: memory, mood: mood, draw: draw))

        let bytes: URLSession.AsyncBytes
        let response: URLResponse
        do {
            (bytes, response) = try await URLSession.shared.bytes(for: request)
        } catch {
            throw ServerError(message: "Can't reach the spirits right now. Check your connection and try again.")
        }

        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        if status != 200 {
            var raw = ""
            for try await line in bytes.lines { raw += line; if raw.count > 4000 { break } }
            throw ServerError(message: Self.message(fromJSON: raw) ?? "The reading couldn't start (error \(status)).")
        }

        var finished = false
        for try await line in bytes.lines {
            guard let data = line.data(using: .utf8),
                  let event = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let type = event["type"] as? String else { continue }
            switch type {
            case "text":
                if let text = event["text"] as? String { await onText(text) }
            case "cards":
                if let cards = try? JSONDecoder().decode(CardsEvent.self, from: data) {
                    await onCards(cards.cardSpread, cards.note)
                }
            case "done":
                finished = true
            case "error":
                throw ServerError(message: event["message"] as? String ?? "The reading was interrupted.")
            default:
                break
            }
        }
        if !finished { throw ServerError(message: "The reading was interrupted.") }
    }

    /// One request with a JSON answer: readings for two and accounts. Throws `ServerError` with the
    /// server's own message when it says no.
    func jsonCall<Body: Encodable>(_ method: String, _ path: String, body: Body?) async throws -> Data {
        var request = URLRequest(url: baseURL.appendingPathComponent(path))
        request.httpMethod = method
        request.timeoutInterval = 20
        request.setValue(deviceID, forHTTPHeaderField: "x-device-id")
        if !Self.appKey.isEmpty { request.setValue(Self.appKey, forHTTPHeaderField: "x-moonlit-key") }
        if let sessionToken { request.setValue("Bearer \(sessionToken)", forHTTPHeaderField: "authorization") }
        if let body {
            request.setValue("application/json", forHTTPHeaderField: "content-type")
            request.httpBody = try JSONEncoder().encode(body)
        }

        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await URLSession.shared.data(for: request)
        } catch {
            throw ServerError(message: "Can't reach the spirits right now. Check your connection and try again.")
        }
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(status) else {
            let answer = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
            throw ServerError(message: answer?["message"] as? String ?? "That didn't work (error \(status)). Try again in a moment.",
                              code: answer?["code"] as? String)
        }
        return data
    }

    private static func message(fromJSON raw: String) -> String? {
        guard let data = raw.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        return obj["message"] as? String
    }
}
