import Foundation

// A reading for two: one person starts it and draws a card, a friend joins with a code and draws theirs,
// and the psychic reads the pair. The server draws both cards and keeps the reading, so both see the same text.

/// What the two of them asked the reading to be about.
enum PairTheme: String, Codable, CaseIterable, Identifiable {
    case friendship, love, question
    var id: String { rawValue }

    var title: String {
        switch self {
        case .friendship: "Our friendship"
        case .love: "Love"
        case .question: "A question we share"
        }
    }
    /// SF Symbol name.
    var symbol: String {
        switch self {
        case .friendship: "person.2"
        case .love: "heart"
        case .question: "questionmark.bubble"
        }
    }
    /// "A reading about …"
    var about: String {
        switch self {
        case .friendship: "your friendship"
        case .love: "love"
        case .question: "a question you share"
        }
    }
}

/// One of the two people, with the card they drew.
struct PairPerson: Codable, Hashable {
    let name: String
    let card: DrawnCard
}

/// A reading for two as this phone knows it. Saved on the phone, and refreshed from the server until it's done.
struct PairReading: Codable, Identifiable, Hashable {
    enum Status: String, Codable {
        /// The inviter has drawn; nobody has joined yet.
        case waiting
        /// Both cards are drawn and the psychic is writing.
        case reading
        case done
        /// The psychic couldn't write it after several tries.
        case failed
        /// Nobody joined within a week.
        case expired
    }

    let id: String
    let code: String
    /// The invite link to share.
    let link: String
    /// "inviter" or "friend": which of the two this phone is.
    let role: String
    var status: Status
    let psychicId: String
    /// "tarot" or "playing".
    let deck: String
    let theme: PairTheme
    let question: String
    let inviter: PairPerson
    var friend: PairPerson?
    var reading: String?
    let createdAt: String
    let expiresAt: String

    var isInviter: Bool { role == "inviter" }
    var isPlaying: Bool { deck == "playing" }
    /// This phone's person, and the other one once they've joined.
    var me: PairPerson? { isInviter ? inviter : friend }
    var other: PairPerson? { isInviter ? friend : inviter }
    /// Still changing on the server, so worth asking about again.
    var isOpen: Bool { status == .waiting || status == .reading }

    var created: Date { Self.date(createdAt) ?? .distantPast }
    var expires: Date? { Self.date(expiresAt) }

    /// The reading as separate messages, split at blank lines like a chat reply.
    var messages: [String] {
        (reading ?? "").components(separatedBy: "\n")
            .split(whereSeparator: { $0.trimmingCharacters(in: .whitespaces).isEmpty })
            .map { $0.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
    }

    private static func date(_ iso: String) -> Date? {
        let withFraction = ISO8601DateFormatter()
        withFraction.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return withFraction.date(from: iso) ?? ISO8601DateFormatter().date(from: iso)
    }
}

/// What someone holding an invite code sees before they join: who invited them and what about. No cards.
struct PairInvite: Decodable, Hashable {
    struct Inviter: Decodable, Hashable { let name: String }
    let code: String
    let psychicId: String
    let theme: PairTheme
    let question: String
    let inviter: Inviter
}

/// The answer to "what is this code?": a reading this phone is part of, or an invitation still open.
enum PairLookup {
    case mine(PairReading)
    case invite(PairInvite)
}

enum PairLink {
    /// Letters and digits a code can contain: no I, L, O, 0 or 1.
    static let alphabet = Set("ABCDEFGHJKMNPQRSTUVWXYZ23456789")
    static let codeLength = 6

    /// Tidies a typed or pasted code: upper case, only characters a code can contain, at most six.
    static func clean(_ raw: String) -> String {
        String(raw.uppercased().filter { alphabet.contains($0) }.prefix(codeLength))
    }

    /// The code in an invite link: `asfate://pair/<code>` or `https://…/r/<code>`.
    static func code(from url: URL) -> String? {
        let parts = url.pathComponents.filter { $0 != "/" }
        let candidate: String?
        if url.scheme?.lowercased() == "asfate" {
            candidate = url.host?.lowercased() == "pair" ? parts.first : nil
        } else {
            candidate = parts.count == 2 && parts[0] == "r" ? parts[1] : nil
        }
        guard let candidate, candidate.count == codeLength else { return nil }
        let code = clean(candidate)
        return code.count == codeLength ? code : nil
    }
}

extension ReadingClient {
    private struct StartBody: Encodable {
        let psychicId: String
        let userName: String
        let theme: PairTheme
        let question: String
    }
    private struct JoinBody: Encodable { let userName: String }
    private struct Role: Decodable { let role: String }

    /// Starts a reading for two: the server draws this person's card and makes the invite code.
    func startPair(psychicID: String, userName: String, theme: PairTheme, question: String) async throws -> PairReading {
        let body = StartBody(psychicId: psychicID, userName: userName, theme: theme, question: question)
        return try JSONDecoder().decode(PairReading.self, from: try await pairCall("POST", "v1/pairs", body: body))
    }

    /// Joins as the friend: the server draws this person's card and the psychic starts writing.
    func joinPair(code: String, userName: String) async throws -> PairReading {
        let data = try await pairCall("POST", "v1/pairs/\(code)/join", body: JoinBody(userName: userName))
        return try JSONDecoder().decode(PairReading.self, from: data)
    }

    /// Where a reading stands, or the invitation for someone yet to join.
    func pair(code: String) async throws -> PairLookup {
        let data = try await pairCall("GET", "v1/pairs/\(code)", body: nil as JoinBody?)
        if try JSONDecoder().decode(Role.self, from: data).role == "guest" {
            return .invite(try JSONDecoder().decode(PairInvite.self, from: data))
        }
        return .mine(try JSONDecoder().decode(PairReading.self, from: data))
    }

    private func pairCall<Body: Encodable>(_ method: String, _ path: String, body: Body?) async throws -> Data {
        var request = URLRequest(url: baseURL.appendingPathComponent(path))
        request.httpMethod = method
        request.timeoutInterval = 20
        request.setValue(deviceID, forHTTPHeaderField: "x-device-id")
        if !Self.appKey.isEmpty { request.setValue(Self.appKey, forHTTPHeaderField: "x-moonlit-key") }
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
            let message = (try? JSONSerialization.jsonObject(with: data) as? [String: Any])?["message"] as? String
            throw ServerError(message: message ?? "That didn't work (error \(status)). Try again in a moment.")
        }
        return data
    }
}
