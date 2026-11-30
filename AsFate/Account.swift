import AuthenticationServices
import CryptoKit
import Foundation
import Security

// Accounts: Sign in with Apple is the only way in. An account is needed to read with a friend,
// and for nothing else; solo readings and onboarding never ask for one.

/// The signed-in person as this phone knows them. The session token itself lives in the Keychain.
struct Account: Codable, Equatable {
    let id: String
    var name: String
    /// Apple's id for the person, used to notice when they revoke the app in their Apple Account settings.
    let appleUserID: String
}

/// The session token, kept in the Keychain so it isn't in backups of the app's settings.
enum SessionStore {
    private static let query: [String: Any] = [
        kSecClass as String: kSecClassGenericPassword,
        kSecAttrService as String: "com.jakubkaczmarski.asfate.session",
        kSecAttrAccount as String: "session",
    ]

    /// Used when the Keychain can't be written (an unsigned simulator build has no access to it):
    /// the session then lasts until the app is closed, instead of failing silently.
    private static var inMemory: String?

    static func load() -> String? {
        if let inMemory { return inMemory }
        var request = query
        request[kSecReturnData as String] = true
        request[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        guard SecItemCopyMatching(request as CFDictionary, &item) == errSecSuccess, let data = item as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    static func save(_ token: String) {
        SecItemDelete(query as CFDictionary)
        var item = query
        item[kSecValueData as String] = Data(token.utf8)
        // Readable after the first unlock, so a check made while the phone is locked still works.
        item[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        inMemory = SecItemAdd(item as CFDictionary, nil) == errSecSuccess ? nil : token
    }

    static func clear() {
        inMemory = nil
        SecItemDelete(query as CFDictionary)
    }
}

/// The random value that ties one sign-in attempt to one identity token.
/// Apple is given its SHA-256; the server is given the value itself and compares.
struct SignInNonce {
    let raw: String
    var hashed: String { SHA256.hash(data: Data(raw.utf8)).map { String(format: "%02x", $0) }.joined() }

    init() {
        var bytes = [UInt8](repeating: 0, count: 32)
        _ = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        raw = Data(bytes).base64EncodedString()
    }
}

extension ReadingClient {
    private struct SignInBody: Encodable {
        let identityToken: String
        let nonce: String
        let authorizationCode: String?
        let name: String
        let psychicId: String
        let avatar: String?
    }
    private struct Nothing: Encodable {}
    /// Sends `"avatar": null` when there is none, which clears it on the server.
    private struct AvatarBody: Encodable {
        let avatar: String?
        enum CodingKeys: String, CodingKey { case avatar }
        func encode(to encoder: Encoder) throws {
            var container = encoder.container(keyedBy: CodingKeys.self)
            try container.encode(avatar, forKey: .avatar)
        }
    }
    struct SignedIn: Decodable {
        struct User: Decodable { let id: String; let name: String; var avatar: String? = nil; var photo: String? = nil }
        let token: String
        let user: User
    }

    func signIn(identityToken: String, nonce: String, authorizationCode: String?, name: String, psychicID: String, avatar: String?) async throws -> SignedIn {
        let body = SignInBody(identityToken: identityToken, nonce: nonce, authorizationCode: authorizationCode, name: name, psychicId: psychicID, avatar: avatar)
        return try JSONDecoder().decode(SignedIn.self, from: try await jsonCall("POST", "v1/auth/apple", body: body))
    }

    /// The signed-in account as the server has it.
    func me() async throws -> SignedIn.User {
        struct Answer: Decodable { let user: SignedIn.User }
        return try JSONDecoder().decode(Answer.self, from: try await jsonCall("GET", "v1/me", body: nil as Nothing?)).user
    }

    /// Uploads a photo (a small JPEG) as the account's avatar.
    func uploadAvatarPhoto(_ jpeg: Data) async throws {
        var request = URLRequest(url: baseURL.appendingPathComponent("v1/me/avatar"))
        request.httpMethod = "PUT"
        request.timeoutInterval = 30
        request.setValue("image/jpeg", forHTTPHeaderField: "content-type")
        request.setValue(deviceID, forHTTPHeaderField: "x-device-id")
        if !Self.appKey.isEmpty { request.setValue(Self.appKey, forHTTPHeaderField: "x-moonlit-key") }
        if let sessionToken { request.setValue("Bearer \(sessionToken)", forHTTPHeaderField: "authorization") }
        guard let (data, response) = try? await URLSession.shared.upload(for: request, from: jpeg) else {
            throw ServerError(message: "Your photo couldn't be sent. Check your connection and try again.")
        }
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(status) else {
            let answer = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
            throw ServerError(message: answer?["message"] as? String ?? "Your photo couldn't be saved (error \(status)).",
                              code: answer?["code"] as? String)
        }
    }

    /// Saves the avatar on the account, so friends see it.
    func saveAvatar(_ avatar: String?) async throws {
        _ = try await jsonCall("PATCH", "v1/me", body: AvatarBody(avatar: avatar))
    }

    func signOut() async throws {
        _ = try await jsonCall("POST", "v1/auth/signout", body: nil as Nothing?)
    }

    func deleteAccount() async throws {
        _ = try await jsonCall("DELETE", "v1/account", body: nil as Nothing?)
    }
}
