import Foundation

// Friends: people you have read with, or who accepted your "add me" link. Needs an account.

struct Friend: Decodable, Identifiable, Hashable {
    let id: String
    let name: String
    /// The avatar they picked, if any, and where their photo is when that is it.
    var avatar: String? = nil
    var photo: String? = nil
    let psychicId: String?
    /// They have turned today's card (only known once you have turned yours).
    let turnedToday: Bool
    /// Their card of the day, shown once both of you have turned today's.
    let card: TarotCard?
}

/// A reading for two a friend started with "Read together" and addressed to you.
struct IncomingPair: Decodable, Identifiable, Hashable {
    let code: String
    let inviterName: String
    var inviterAvatar: String? = nil
    var inviterPhoto: String? = nil
    let theme: PairTheme
    let question: String
    let psychicId: String
    var id: String { code }
}

struct BlockedPerson: Decodable, Identifiable, Hashable {
    let id: String
    let name: String
}

struct FriendsList: Decodable, Equatable {
    var friends: [Friend]
    var incoming: [IncomingPair]
    var blocked: [BlockedPerson]
}

/// Why someone is being reported.
enum ReportReason: String, CaseIterable, Identifiable {
    case harassment, inappropriate, spam, other
    var id: String { rawValue }
    var title: String {
        switch self {
        case .harassment: "Harassment or bullying"
        case .inappropriate: "Offensive name, photo or question"
        case .spam: "Spam"
        case .other: "Something else"
        }
    }
}

enum FriendLink {
    static let codeLength = 10

    /// The code in an "add me" link: `asfate://friend/<code>` or `https://…/f/<code>`.
    static func code(from url: URL) -> String? {
        let parts = url.pathComponents.filter { $0 != "/" }
        let candidate: String?
        if url.scheme?.lowercased() == "asfate" {
            candidate = url.host?.lowercased() == "friend" ? parts.first : nil
        } else {
            candidate = parts.count == 2 && parts[0] == "f" ? parts[1] : nil
        }
        guard let candidate, candidate.count == codeLength else { return nil }
        let code = String(candidate.uppercased().filter { PairLink.alphabet.contains($0) })
        return code.count == codeLength ? code : nil
    }
}

extension ReadingClient {
    private struct Nothing: Encodable {}
    private struct Reason: Encodable { let reason: String }
    private struct DailyCard: Encodable { let day: String; let card: String }
    struct FriendInvite: Decodable { let code: String; let link: String }
    private struct InvitePreview: Decodable {
        struct Inviter: Decodable { let name: String }
        let inviter: Inviter
    }

    func friends() async throws -> FriendsList {
        try JSONDecoder().decode(FriendsList.self, from: try await jsonCall("GET", "v1/friends", body: nil as Nothing?))
    }

    func removeFriend(_ id: String) async throws {
        _ = try await jsonCall("DELETE", "v1/friends/\(id)", body: nil as Nothing?)
    }

    func block(_ id: String) async throws {
        _ = try await jsonCall("POST", "v1/friends/\(id)/block", body: nil as Nothing?)
    }

    func unblock(_ id: String) async throws {
        _ = try await jsonCall("DELETE", "v1/blocks/\(id)", body: nil as Nothing?)
    }

    func report(friend id: String, reason: ReportReason) async throws {
        _ = try await jsonCall("POST", "v1/friends/\(id)/report", body: Reason(reason: reason.rawValue))
    }

    /// Reports the other person in a reading for two, or the invitation itself.
    func report(pair code: String, reason: ReportReason) async throws {
        _ = try await jsonCall("POST", "v1/pairs/\(code)/report", body: Reason(reason: reason.rawValue))
    }

    func block(pair code: String) async throws {
        _ = try await jsonCall("POST", "v1/pairs/\(code)/block", body: nil as Nothing?)
    }

    func makeFriendInvite() async throws -> FriendInvite {
        try JSONDecoder().decode(FriendInvite.self, from: try await jsonCall("POST", "v1/friend-invites", body: nil as Nothing?))
    }

    /// The name of the person an "add me" link is from.
    func friendInvite(code: String) async throws -> String {
        let data = try await jsonCall("GET", "v1/friend-invites/\(code)", body: nil as Nothing?)
        return try JSONDecoder().decode(InvitePreview.self, from: data).inviter.name
    }

    func acceptFriendInvite(code: String) async throws {
        _ = try await jsonCall("POST", "v1/friend-invites/\(code)/accept", body: nil as Nothing?)
    }

    func reportDailyCard(day: String, card: String) async throws {
        _ = try await jsonCall("PUT", "v1/daily-card", body: DailyCard(day: day, card: card))
    }
}
