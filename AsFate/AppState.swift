import AuthenticationServices
import SwiftUI

enum Route: Hashable {
    case profile(String)
    case chat(String)
    case readings
    /// Start a reading for two.
    case pairStart
    /// Join one with an invite code.
    case pairJoin(String)
    /// A reading for two this phone is part of, by id.
    case pair(String)
    /// Start a reading for two with this friend (by id), without a link.
    case pairWith(String)
    case friends
    /// Accept an "add me" link.
    case friendInvite(String)
}

@MainActor
final class AppState: ObservableObject {
    @Published var userName: String { didSet { defaults.set(userName, forKey: "userName"); nameChanged() } }

    /// Morning messages include the name; rewrite them once typing has paused.
    private var nameDebounce: Task<Void, Never>?
    private func nameChanged() {
        guard morningMessagesOn else { return }
        nameDebounce?.cancel()
        nameDebounce = Task { [weak self] in
            try? await Task.sleep(for: .seconds(1))
            guard !Task.isCancelled else { return }
            self?.refreshMorningMessages()
        }
    }
    @Published var sign: String? { didSet { defaults.set(sign, forKey: "sign") } }
    @Published var onboarded: Bool { didSet { defaults.set(onboarded, forKey: "onboarded") } }
    @Published var threads: [String: [ChatMessage]] { didSet { saveThreads() } }
    /// Readings for two this phone started or joined, newest first.
    @Published private(set) var pairReadings: [PairReading] { didSet { savePairReadings() } }
    /// The avatar you picked for readings for two and your friends list: one of `AvatarChoice`, or "photo"
    /// for your own picture (see `AvatarPhotos`). Nil: your initial.
    @Published var avatarID: String? {
        didSet {
            defaults.set(avatarID, forKey: "avatar")
            guard avatarID != oldValue, account != nil, !adoptingAccountPhoto, let client else { return }
            if avatarID == "photo" {
                uploadAvatarPhoto()
            } else {
                // Picking anything else also removes the photo from the server; it stays on this phone.
                let avatar = avatarID
                Task { try? await client.saveAvatar(avatar) }
            }
        }
    }
    /// Set while a photo already on the account is being brought to this phone, so it isn't sent straight back.
    private var adoptingAccountPhoto = false
    /// Why your photo couldn't be saved on your account, if it couldn't. Shown beside the picker.
    @Published var avatarProblem: String?

    /// Sends your photo to your account, so the other person in a reading and your friends see it.
    /// Before you have an account it waits on the phone and is sent when you sign in.
    func uploadAvatarPhoto() {
        avatarProblem = nil
        guard account != nil, let client, let jpeg = AvatarPhotos.shared.ownData else { return }
        Task {
            do {
                try await withSession { try await client.uploadAvatarPhoto(jpeg) }
            } catch {
                avatarProblem = error.localizedDescription
            }
        }
    }
    /// The signed-in account, if any. Only readings for two need one.
    @Published private(set) var account: Account? {
        didSet {
            if let account, let data = try? JSONEncoder().encode(account) { defaults.set(data, forKey: "account") }
            else { defaults.removeObject(forKey: "account") }
        }
    }
    #if DEBUG
    /// Debug builds can read with a friend without signing in, since the simulator has no Apple Account.
    @Published var debugSkipSignIn = false
    #endif
    /// Friends, invitations from them and blocked people, as of the last time the server was asked. Nil until then.
    @Published private(set) var friends: FriendsList?
    /// An invite link opened before onboarding was finished; opened once it is.
    @Published var pendingPairCode: String?
    @Published var pendingFriendCode: String?
    @Published var answeringFor: String?
    /// The psychic currently shown as typing.
    @Published var typingFor: String?
    @Published var path: [Route] = []
    /// Where readings come from. Empty means demo mode (pre-written replies).
    @Published var serverURL: String { didSet { defaults.set(serverURL, forKey: "serverURL"); serverOnline = nil } }
    /// nil = not checked yet.
    @Published var serverOnline: Bool?

    /// Your psychic: reads your card of the day and sends morning messages.
    @Published var matchedPsychicID: String {
        didSet { defaults.set(matchedPsychicID, forKey: "matchedPsychic"); refreshMorningMessages() }
    }
    /// Day (see `Daily.dayKey`) the card of the day was last revealed, and the streak up to that day.
    @Published private(set) var dailyRevealDay: String? { didSet { defaults.set(dailyRevealDay, forKey: "dailyRevealDay") } }
    @Published private(set) var dailyStreakCount: Int { didSet { defaults.set(dailyStreakCount, forKey: "dailyStreak") } }
    /// The user turned on morning messages (iOS permission is checked separately).
    @Published var morningMessagesOn: Bool {
        didSet { defaults.set(morningMessagesOn, forKey: "morningMessagesOn"); refreshMorningMessages() }
    }
    /// The user said "Not now" to the morning-message prompt on the home screen.
    @Published var morningPromptDismissed: Bool { didSet { defaults.set(morningPromptDismissed, forKey: "morningPromptDismissed") } }

    /// Fate+ is unlocked: no daily message limit. Set from StoreKit's verified entitlements
    /// (see `Store` and `setPlusEntitlement`); the saved value only covers the moment before the first check.
    @Published private(set) var isPlus: Bool { didSet { defaults.set(isPlus, forKey: "isPlus") } }
    /// Free messages used on `freeDay`.
    @Published private var freeUsed: Int { didSet { defaults.set(freeUsed, forKey: "freeUsed") } }
    @Published private var freeDay: String? { didSet { defaults.set(freeDay, forKey: "freeDay") } }
    /// Day a reply was locked; the composer shows the unlock bar for the rest of that day.
    @Published private var lockedDay: String? { didSet { defaults.set(lockedDay, forKey: "lockedDay") } }

    private let defaults = UserDefaults.standard
    private let deviceID: String
    private var demoTurn: [String: Int] = [:]

    var isLive: Bool { client != nil }

    private var client: ReadingClient? {
        let trimmed = serverURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let url = URL(string: trimmed), url.scheme != nil else { return nil }
        AvatarPhotos.shared.baseURL = url
        return ReadingClient(baseURL: url, deviceID: deviceID, sessionToken: account == nil ? nil : SessionStore.load())
    }

    init() {
        userName = defaults.string(forKey: "userName") ?? ""
        sign = defaults.string(forKey: "sign")
        onboarded = defaults.bool(forKey: "onboarded")
        if let data = defaults.data(forKey: "threads"),
           let saved = try? JSONDecoder().decode([String: [ChatMessage]].self, from: data) {
            threads = saved
        } else {
            threads = [:]
        }
        if let data = defaults.data(forKey: "pairReadings"),
           let saved = try? JSONDecoder().decode([PairReading].self, from: data) {
            pairReadings = saved
        } else {
            pairReadings = []
        }
        let savedAvatar = defaults.string(forKey: "avatar")
        avatarID = savedAvatar == "photo" && AvatarPhotos.shared.own != nil ? "photo" : AvatarChoice.find(savedAvatar)?.id
        if let data = defaults.data(forKey: "account"), let saved = try? JSONDecoder().decode(Account.self, from: data) {
            account = saved
        } else {
            account = nil
            // The Keychain outlives a deleted app; a token with no account beside it is from an earlier install.
            SessionStore.clear()
        }
        var debugSignedIn = false
        #if DEBUG
        // The simulator has no Apple Account, so a debug build can be launched already signed in with a
        // session made by hand on a test server: -debugSessionToken <token> -debugAccountID <id> -debugAccountName <name>
        if let token = defaults.string(forKey: "debugSessionToken"), let id = defaults.string(forKey: "debugAccountID") {
            SessionStore.save(token)
            account = Account(id: id, name: defaults.string(forKey: "debugAccountName") ?? "", appleUserID: "debug")
            debugSignedIn = true
        }
        #endif
        serverURL = defaults.string(forKey: "serverURL") ?? ReadingClient.defaultServerURL
        if let saved = defaults.string(forKey: "deviceID") {
            deviceID = saved
        } else {
            deviceID = UUID().uuidString
            defaults.set(deviceID, forKey: "deviceID")
        }
        let goal = defaults.string(forKey: "onboardingGoal")
        matchedPsychicID = defaults.string(forKey: "matchedPsychic")
            ?? OnboardingCatalog.goals.first { $0.id == goal }?.psychicID
            ?? "selene"
        dailyRevealDay = defaults.string(forKey: "dailyRevealDay")
        dailyStreakCount = defaults.integer(forKey: "dailyStreak")
        morningMessagesOn = defaults.bool(forKey: "morningMessagesOn")
        morningPromptDismissed = defaults.bool(forKey: "morningPromptDismissed")
        isPlus = defaults.bool(forKey: "isPlus")
        freeUsed = defaults.integer(forKey: "freeUsed")
        freeDay = defaults.string(forKey: "freeDay")
        lockedDay = defaults.string(forKey: "lockedDay")
        if debugSignedIn {
            // Run the same step a real sign-in runs afterwards, asking the server what the account has.
            Task { @MainActor [weak self] in
                guard let self, let client = self.client else { return }
                let me = try? await client.me()
                self.afterSignIn(savedAvatar: me?.avatar, savedPhoto: me?.photo)
            }
        }
    }

    // MARK: Free messages and Fate+

    /// Messages a day without Fate+. The onboarding reading and the first question
    /// about the card of the day don't count.
    static let freeMessagesPerDay = 3

    /// The goal picked in onboarding, used to personalise the paywall.
    var onboardingGoal: OnboardingGoal? {
        let id = defaults.string(forKey: "onboardingGoal")
        return OnboardingCatalog.goals.first { $0.id == id }
    }

    var freeMessagesLeft: Int {
        let used = freeDay == Daily.dayKey() ? freeUsed : 0
        return max(0, Self.freeMessagesPerDay - used)
    }

    /// Today's free messages are gone and a reply was locked: the composer becomes the unlock bar.
    var isLimitReached: Bool { !isPlus && lockedDay == Daily.dayKey() }

    /// Called with every StoreKit entitlement check: turns Fate+ on (unlocking waiting replies) or off.
    func setPlusEntitlement(_ active: Bool) {
        let active = active || defaults.bool(forKey: "testPlus")
        if active, !isPlus {
            unlockPlus()
        } else if !active, isPlus {
            isPlus = false
            Analytics.track(.subscriptionEnded)
        }
    }

    /// Unlocks Fate+ locally, without StoreKit: used while `Store.mockPurchases` is on (TestFlight),
    /// and in debug builds that have no StoreKit products (launched outside Xcode).
    func unlockPlusForTesting() {
        defaults.set(true, forKey: "testPlus")
        unlockPlus()
    }

    /// Unlocks Fate+ and every locked reply (including the rest of the onboarding reading). Called after StoreKit verifies an entitlement, or by the test unlock.
    private func unlockPlus() {
        isPlus = true
        lockedDay = nil
        var owed: [Psychic] = []
        for p in Catalog.psychics {
            guard let thread = threads[p.id], thread.contains(where: { $0.locked == true }) else { continue }
            // A stand-in at the end of a thread is a question still waiting for its answer.
            if thread.last?.awaitingReply == true { owed.append(p) }
            threads[p.id] = thread.filter { $0.awaitingReply != true }
                .map { var m = $0; m.locked = nil; return m }
        }
        guard !owed.isEmpty else { return }
        Task {
            for p in owed {
                // One reply at a time, like everywhere else.
                while answeringFor != nil { try? await Task.sleep(for: .seconds(0.3)) }
                guard let thread = threads[p.id], let asked = thread.lastIndex(where: { $0.role == .user }) else { continue }
                answeringFor = p.id
                await reply(as: p, to: thread[asked].text,
                            ritual: thread[asked...].contains { $0.role == .ritual }, locked: false, usedFree: false)
            }
        }
    }

    /// Shown blurred in place of a locked reply. Says nothing a reading would, in case it's read through the blur.
    static let lockedReplyStandIn = "Your reading is waiting for you. Unlock Fate+ and I'll tell you everything the signs are showing me about this."

    /// Clears the local test unlock and the message counts. A real (sandbox or StoreKit-file)
    /// subscription comes back at the next entitlement check; cancel it in the StoreKit transaction manager.
    func resetPlusForTesting() {
        defaults.removeObject(forKey: "testPlus")
        isPlus = false
        freeUsed = 0
        freeDay = nil
        lockedDay = nil
    }

    /// Counts a message against today's allowance. Returns whether its reply must be locked.
    /// The unlock bar appears once the locked reply has arrived (see `respond`).
    private func meterMessage() -> (locked: Bool, usedFree: Bool) {
        guard !isPlus else { return (false, false) }
        let today = Daily.dayKey()
        if freeDay != today { freeDay = today; freeUsed = 0 }
        if freeUsed < Self.freeMessagesPerDay {
            freeUsed += 1
            return (false, true)
        }
        return (true, false)
    }

    // MARK: Daily: card of the day, streak, morning messages

    var matchedPsychic: Psychic { Catalog.psychic(matchedPsychicID) }

    var todaysCard: TarotCard { Daily.card(seed: deviceID) }

    /// Makes the daily card differ between installs.
    var dailySeed: String { deviceID }

    var revealedToday: Bool { dailyRevealDay == Daily.dayKey() }

    /// Days in a row the card was revealed; 0 once a day is missed.
    var dailyStreak: Int {
        guard let day = dailyRevealDay else { return 0 }
        return day == Daily.dayKey() || day == Daily.dayKey(daysFrom: Date(), -1) ? dailyStreakCount : 0
    }

    func revealDailyCard() {
        guard !revealedToday else { return }
        dailyStreakCount = dailyRevealDay == Daily.dayKey(daysFrom: Date(), -1) ? dailyStreakCount + 1 : 1
        dailyRevealDay = Daily.dayKey()
        Analytics.track(.dailyCardRevealed, ["streak": String(dailyStreakCount)])
        Task { await shareDailyCard() }
    }

    /// Opens your psychic's chat and asks about today's card.
    func askAboutDailyCard() {
        revealDailyCard()
        guard onboarded else { return }
        let card = todaysCard
        path = []
        // The first question about today's card is free.
        let free = defaults.string(forKey: "dailyAskDay") != Daily.dayKey()
        defaults.set(Daily.dayKey(), forKey: "dailyAskDay")
        openChat(matchedPsychic, asking: "My card of the day is \(card.name). What does it mean for me today?",
                 note: Daily.cardNote(card), free: free)
    }

    /// Asks iOS for permission and, if granted, schedules the next week of messages.
    func enableMorningMessages() async -> Bool {
        let granted = await MorningMessages.requestPermission()
        morningPromptDismissed = true
        morningMessagesOn = granted
        Analytics.track(.morningMessagesAnswered, ["granted": String(granted)])
        return granted
    }

    /// Rewrites the scheduled messages, e.g. after a name or psychic change. Safe to call often.
    func refreshMorningMessages() {
        guard morningMessagesOn else { MorningMessages.cancelAll(); return }
        let psychic = matchedPsychic
        let name = userName.trimmingCharacters(in: .whitespaces)
        let seed = deviceID
        Task { await MorningMessages.schedule(psychic: psychic, name: name, seed: seed) }
    }

    #if DEBUG
    func sendTestMorningMessage() {
        let psychic = matchedPsychic, name = userName.trimmingCharacters(in: .whitespaces), seed = deviceID
        Task {
            if !(await MorningMessages.isAuthorized()) { _ = await MorningMessages.requestPermission() }
            await MorningMessages.sendTest(psychic: psychic, name: name, seed: seed)
        }
    }
    #endif

    // MARK: Server

    func checkServer() async {
        guard let client else { serverOnline = nil; return }
        serverOnline = await client.health()
        if serverOnline == true { await syncDirectory(client) }
    }

    /// Downloads psychic photos that changed in Psychic Studio. Unchanged ones aren't fetched again.
    func syncPhotos() {
        guard let client else { return }
        Task { await syncDirectory(client) }
    }

    /// Fetches the psychics from the server (text set in Psychic Studio, new psychics) and their photos.
    private func syncDirectory(_ client: ReadingClient) async {
        if await PsychicPhotos.shared.sync(baseURL: client.baseURL) {
            objectWillChange.send() // the list of psychics changed: redraw
        }
    }

    // MARK: Readings

    var readings: [(psychic: Psychic, messages: [ChatMessage])] {
        Catalog.psychics.compactMap { p in
            let thread = threads[p.id] ?? []
            return thread.contains { $0.role == .user } ? (p, thread) : nil
        }
    }

    func clearReadings() {
        threads = [:]
        pairReadings = []
    }

    // MARK: Account

    /// Starting or joining a reading for two needs an account.
    var canReadWithFriends: Bool {
        #if DEBUG
        if debugSkipSignIn { return true }
        #endif
        return account != nil
    }

    /// Finishes Sign in with Apple: hands Apple's identity token to the server and keeps the session it returns.
    func signIn(with credential: ASAuthorizationAppleIDCredential, nonce: SignInNonce) async throws {
        guard let tokenData = credential.identityToken, let identityToken = String(data: tokenData, encoding: .utf8) else {
            throw ReadingClient.ServerError(message: "Apple didn't return a sign-in. Try again.")
        }
        let code = credential.authorizationCode.flatMap { String(data: $0, encoding: .utf8) }
        let name = userName.trimmingCharacters(in: .whitespacesAndNewlines)
        let signedIn = try await pairClient().signIn(identityToken: identityToken, nonce: nonce.raw, authorizationCode: code,
                                                     name: name, psychicID: matchedPsychicID, avatar: avatarID)
        SessionStore.save(signedIn.token)
        account = Account(id: signedIn.user.id, name: signedIn.user.name, appleUserID: credential.user)
        Analytics.track(.signedIn)
        afterSignIn(savedAvatar: signedIn.user.avatar, savedPhoto: signedIn.user.photo)
    }

    /// Settles the avatar between this phone and the account once signed in, and registers for pushes.
    /// - A photo chosen on this phone before signing in has been waiting here: it is uploaded now.
    /// - Otherwise an account that already has an avatar keeps it, and this phone takes it on.
    private func afterSignIn(savedAvatar: String?, savedPhoto: String?) {
        if avatarID == "photo" {
            uploadAvatarPhoto()
        } else if savedAvatar == "photo", let savedPhoto {
            Task { await adoptAccountPhoto(at: savedPhoto) }
        } else if let saved = AvatarChoice.find(savedAvatar) {
            avatarID = saved.id
        }
        sendPushToken()
    }

    /// Fetches the photo already on the account, so it shows on this phone too.
    private func adoptAccountPhoto(at path: String) async {
        guard let base = client?.baseURL, let url = URL(string: path, relativeTo: base),
              let (data, response) = try? await URLSession.shared.data(from: url),
              (response as? HTTPURLResponse)?.statusCode == 200,
              AvatarPhotos.shared.setOwn(from: data) else { return }
        adoptingAccountPhoto = true
        avatarID = "photo"
        adoptingAccountPhoto = false
    }

    /// Signs out on this phone. Readings for two already saved here stay.
    func signOut() {
        let client = self.client
        forgetAccount()
        Task { try? await client?.signOut() }
    }

    /// Deletes the account on the server, with its readings for two, and signs out here.
    func deleteAccount() async throws {
        try await pairClient().deleteAccount()
        forgetAccount()
        pairReadings = []
        Analytics.track(.accountDeleted)
    }

    /// Signs out here if Apple says the person has stopped using their Apple Account with this app.
    func checkAppleCredential() {
        guard let account else { return }
        ASAuthorizationAppleIDProvider().getCredentialState(forUserID: account.appleUserID) { state, error in
            // When the check itself fails (offline, no Apple Account on the device) the state reads as
            // revoked too, so only a clean answer counts.
            guard error == nil, state == .revoked else { return }
            Task { @MainActor in self.forgetAccount() }
        }
    }

    private func forgetAccount() {
        SessionStore.clear()
        account = nil
        friends = nil
        sendPushToken()
    }

    /// Runs a server call; if the server says the session is over, signs out here so the next step asks again.
    private func withSession<T>(_ call: () async throws -> T) async throws -> T {
        do {
            return try await call()
        } catch let error as ReadingClient.ServerError where error.code == "signed_out" || error.code == "sign_in_required" {
            forgetAccount()
            throw error
        }
    }

    // MARK: Readings for two

    /// Readings for two a week without Fate+. Joining a friend's reading never counts.
    static let freePairStartsPerWeek = 1

    /// When this phone last started a free reading for two.
    private var lastFreePairStart: Date? {
        let saved = defaults.double(forKey: "pairFreeStart")
        return saved > 0 ? Date(timeIntervalSince1970: saved) : nil
    }

    /// The day the next free reading for two opens up, or nil if one can be started now.
    var nextFreePairStart: Date? {
        guard !isPlus, let last = lastFreePairStart else { return nil }
        let next = last.addingTimeInterval(7 * 24 * 60 * 60)
        return next > Date() ? next : nil
    }

    func pairReading(_ id: String) -> PairReading? { pairReadings.first { $0.id == id } }

    private func pairClient() throws -> ReadingClient {
        guard let client else {
            throw ReadingClient.ServerError(message: "Readings for two need the live server. Turn it on in Settings.")
        }
        return client
    }

    /// Starts a reading for two with your psychic: draws your card and makes the invite.
    /// `counted: false` leaves the weekly free reading untouched (the phones-held-together easter egg).
    func startPair(name: String, theme: PairTheme, question: String, friendID: String? = nil, counted: Bool = true) async throws -> PairReading {
        let client = try pairClient()
        let pair = try await withSession {
            try await client.startPair(psychicID: matchedPsychicID, userName: name, theme: theme, question: question,
                                       friendID: friendID, avatar: avatarID)
        }
        if !isPlus && counted { defaults.set(Date().timeIntervalSince1970, forKey: "pairFreeStart") }
        keep(pair)
        Analytics.track(.pairStarted, ["theme": theme.rawValue, "psychic": pair.psychicId])
        return pair
    }

    /// What an invite code leads to. A reading this phone is already part of is saved on the way.
    func lookUpPair(code: String) async throws -> PairLookup {
        let client = try pairClient()
        let found = try await withSession { try await client.pair(code: code) }
        if case .mine(let pair) = found { keep(pair) }
        return found
    }

    /// Joins a friend's reading: draws your card, and the psychic starts on the pair.
    func joinPair(code: String, name: String) async throws -> PairReading {
        let client = try pairClient()
        let pair = try await withSession { try await client.joinPair(code: code, userName: name, avatar: avatarID) }
        keep(pair)
        Analytics.track(.pairJoined, ["theme": pair.theme.rawValue, "psychic": pair.psychicId])
        return pair
    }

    /// Asks the server where one reading stands. Quietly does nothing if it can't be reached.
    /// `evenIfDone` also re-reads a finished one, to pick up anything saved before the app knew about it (avatars).
    func refreshPair(_ id: String, evenIfDone: Bool = false) async {
        guard let pair = pairReading(id), pair.isOpen || evenIfDone, let client else { return }
        if case .mine(let fresh)? = try? await client.pair(code: pair.code) { keep(fresh) }
    }

    /// Checks every reading still waiting on a friend or on the psychic. Run when the app comes forward.
    func refreshOpenPairs() {
        let open = pairReadings.filter(\.isOpen).map(\.id)
        guard !open.isEmpty else { return }
        Task { for id in open { await refreshPair(id) } }
    }

    /// Removes a reading from this phone. An invitation of yours that nobody has joined is also
    /// withdrawn on the server, so it can't be joined after you've let go of it.
    func deletePair(_ id: String) {
        if let pair = pairReading(id), pair.isInviter, pair.status == .waiting, let client {
            Task { try? await client.withdrawPair(code: pair.code) }
        }
        pairReadings.removeAll { $0.id == id }
    }

    /// Opens an invite link: `asfate://pair/<code>` for a reading, `asfate://friend/<code>` to add a friend.
    /// Before onboarding is done, it is kept for afterwards.
    func openLink(_ url: URL) {
        if let code = FriendLink.code(from: url) {
            if onboarded { openFriendInvite(code: code) } else { pendingFriendCode = code }
        } else if let code = PairLink.code(from: url) {
            if onboarded { openPair(code: code) } else { pendingPairCode = code }
        }
    }

    /// Opens whatever link arrived before onboarding was finished.
    func openPendingLink() {
        if let code = pendingPairCode { openPair(code: code) }
        else if let code = pendingFriendCode { openFriendInvite(code: code) }
    }

    func openFriendInvite(code: String) {
        pendingFriendCode = nil
        let route = Route.friendInvite(code)
        if path.last != route { path = [route] }
    }

    // MARK: Phones held together

    private var nearbyName: String {
        let name = (account?.name ?? "").isEmpty ? userName : (account?.name ?? "")
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? "A friend" : trimmed
    }

    /// Two phones touched and this one starts the reading: draws your card and returns the code for
    /// the other phone. It doesn't use up the weekly free reading.
    func startNearbyPair(with friendName: String) async -> String? {
        guard let pair = try? await startPair(name: nearbyName, theme: .friendship, question: "", counted: false) else { return nil }
        Analytics.track(.nearbyTouched, ["role": "inviter"])
        path = [.pair(pair.id)]
        return pair.code
    }

    /// Two phones touched and the other one started the reading: draw your card and show it.
    /// Returns what went wrong, if anything; there is nowhere to show it, so it is only logged in debug builds.
    @discardableResult
    func joinNearbyPair(code: String) async -> String? {
        do {
            let pair = try await joinPair(code: code, name: nearbyName)
            Analytics.track(.nearbyTouched, ["role": "friend"])
            path = [.pair(pair.id)]
            return nil
        } catch {
            return error.localizedDescription
        }
    }

    /// Tells the nearby engine whether it may run: the app is set up and the person may read with friends.
    func updateNearby(active: Bool) {
        Nearby.shared.app = self
        Nearby.shared.allowed = active && onboarded && canReadWithFriends && isLive
    }

    // MARK: Push notifications

    /// Asks iOS for permission to notify, then registers for pushes. Returns whether it was granted.
    func askToNotify() async -> Bool {
        let granted = await MorningMessages.requestPermission()
        Analytics.track(.pushAnswered, ["granted": String(granted)])
        if granted { UIApplication.shared.registerForRemoteNotifications() }
        return granted
    }

    /// Registers for pushes if notifications are already allowed (for morning messages, say). Never prompts.
    func registerForPushIfAllowed() {
        Task {
            if await MorningMessages.isAuthorized() { UIApplication.shared.registerForRemoteNotifications() }
        }
    }

    /// iOS handed over this install's push token: keep it and tell the server.
    func pushTokenReceived(_ token: String) {
        defaults.set(token, forKey: "pushToken")
        sendPushToken()
    }

    /// Tells the server where to reach this phone, and whose account is on it now. Run again whenever
    /// the account changes, so a signed-out phone stops getting that account's notifications.
    private func sendPushToken() {
        guard let token = defaults.string(forKey: "pushToken"), let client else { return }
        Task { try? await client.registerPush(token: token) }
    }

    /// A notification about a reading for two was tapped: show that reading, or the screen to join it.
    func openPairFromPush(code: String) {
        guard onboarded else {
            pendingPairCode = code
            return
        }
        Task {
            // Fetch first, so a reading this phone is part of opens straight on the result.
            if let known = pairReadings.first(where: { $0.code == code }) { await refreshPair(known.id) }
            openPair(code: code)
        }
    }

    // MARK: Friends

    /// Asks the server for friends, their cards of the day, invitations and blocked people. Needs an account.
    func refreshFriends() async throws {
        guard account != nil else { return }
        let client = try pairClient()
        // Send today's card first, so friends' cards for today come back in the same answer.
        await shareDailyCard()
        friends = try await withSession { try await client.friends() }
    }

    /// Tells the server which card of the day you turned, so friends who have turned theirs can see it.
    func shareDailyCard() async {
        guard account != nil, revealedToday, let client else { return }
        try? await client.reportDailyCard(day: Daily.dayKey(), card: todaysCard.name)
    }

    /// Makes an "add me" link to send to someone.
    func makeFriendLink() async throws -> URL {
        let client = try pairClient()
        let invite = try await withSession { try await client.makeFriendInvite() }
        guard let url = URL(string: invite.link) else { throw ReadingClient.ServerError(message: "The link couldn't be made. Try again.") }
        return url
    }

    /// The name of the person an "add me" link is from. Needs no account.
    func friendInviteName(code: String) async throws -> String {
        try await pairClient().friendInvite(code: code)
    }

    func acceptFriendInvite(code: String) async throws {
        let client = try pairClient()
        try await withSession { try await client.acceptFriendInvite(code: code) }
        Analytics.track(.friendAdded, ["via": "link"])
        try? await refreshFriends()
    }

    func removeFriend(_ friend: Friend) async throws {
        let client = try pairClient()
        try await withSession { try await client.removeFriend(friend.id) }
        try? await refreshFriends()
    }

    func block(friendID: String) async throws {
        let client = try pairClient()
        try await withSession { try await client.block(friendID) }
        Analytics.track(.personBlocked)
        try? await refreshFriends()
    }

    func unblock(_ person: BlockedPerson) async throws {
        let client = try pairClient()
        try await withSession { try await client.unblock(person.id) }
        try? await refreshFriends()
    }

    func report(friendID: String, reason: ReportReason) async throws {
        let client = try pairClient()
        try await withSession { try await client.report(friend: friendID, reason: reason) }
        Analytics.track(.personReported, ["reason": reason.rawValue])
    }

    /// Reports the other person in a reading for two, or an invitation. Works without an account.
    func report(pairCode: String, reason: ReportReason) async throws {
        try await pairClient().report(pair: pairCode, reason: reason)
        Analytics.track(.personReported, ["reason": reason.rawValue])
    }

    /// Blocks the other person in a reading for two and removes the reading from this phone.
    func block(pair: PairReading) async throws {
        let client = try pairClient()
        try await withSession { try await client.block(pair: pair.code) }
        Analytics.track(.personBlocked)
        deletePair(pair.id)
        try? await refreshFriends()
    }

    /// Shows the reading with this code if this phone is part of it, or the screen to join it.
    func openPair(code: String) {
        pendingPairCode = nil
        let route: Route = pairReadings.first { $0.code == code }.map { .pair($0.id) } ?? .pairJoin(code)
        if path.last != route { path = [route] }
    }

    private func keep(_ pair: PairReading) {
        let before = pairReading(pair.id)
        guard before != pair else { return }
        var all = pairReadings.filter { $0.id != pair.id }
        all.append(pair)
        pairReadings = all.sorted { $0.created > $1.created }
        if pair.status == .done, before?.status != .done, before != nil {
            Analytics.track(.pairCompleted, ["theme": pair.theme.rawValue, "role": pair.role])
        }
    }

    private func savePairReadings() {
        if let data = try? JSONEncoder().encode(pairReadings) { defaults.set(data, forKey: "pairReadings") }
    }

    func greeting(for p: Psychic) -> String {
        let name = userName.trimmingCharacters(in: .whitespaces)
        var text = p.greeting.replacingOccurrences(of: "{name}", with: name.isEmpty ? p.defaultName : name)
        if let sign { text += " " + p.signLine.replacingOccurrences(of: "{sign}", with: sign) }
        return text
    }

    /// `free` messages don't count against the daily limit (the onboarding reading, the daily card).
    func openChat(_ p: Psychic, asking question: String? = nil, note: String? = nil, free: Bool = false) {
        ensureThread(p)
        if path.last != .chat(p.id) { path.append(.chat(p.id)) }
        if let question { send(question, to: p, note: note, free: free) }
    }

    // MARK: Onboarding

    /// Saves the onboarding answers, enters the app and, if given, opens the first reading.
    /// If the reading was started early (`startTeaser`), that reading is delivered instead of a new one.
    func completeOnboarding(goal: String?, pains: [String], match: Psychic, question: String?, note: String?) {
        defaults.set(goal, forKey: "onboardingGoal")
        defaults.set(pains, forKey: "onboardingPains")
        matchedPsychicID = match.id
        Analytics.track(.onboardingCompleted, ["goal": goal ?? "none", "psychic": match.id, "painCount": String(pains.count)])
        path = []
        onboarded = true
        guard let question else { return }
        if let task = teaserTask {
            deliverTeaser(task, as: match, question: question, note: note)
        } else {
            openChat(match, asking: question, note: note, free: true)
        }
    }

    func replayOnboarding() {
        teaserTask?.cancel()
        teaserTask = nil
        teaser = nil
        path = []
        onboarded = false
    }

    // MARK: Onboarding teaser
    // The first reading is fetched while the user looks at their cards. Without Fate+ only the
    // first `teaserVisible` bubbles are readable; the rest are real text shown blurred, unlocked by Fate+.

    enum Teaser: Equatable { case loading, ready([String]), failed }
    /// The early first reading, shown on the onboarding result screen.
    @Published private(set) var teaser: Teaser?
    private var teaserTask: Task<[String]?, Never>?
    /// Bubbles of the first reading readable without Fate+.
    static let teaserVisible = 1

    /// Starts the first reading in the background, so it's ready by the time the cards are on screen.
    func startTeaser(_ p: Psychic, question: String, note: String) {
        teaserTask?.cancel()
        teaser = .loading
        // The same turns the chat would send: the greeting, then the question with the spread.
        let turns: [ReadingClient.Turn] = [
            .init(role: "user", content: "(The user opens a reading with you.)"),
            .init(role: "assistant", content: greeting(for: p)),
            .init(role: "user", content: question + "\n\n" + note),
        ]
        let name = userName.trimmingCharacters(in: .whitespaces)
        let sign = sign
        teaserTask = Task { [weak self] in
            guard let self else { return nil }
            let result = await self.fetchReply(p, question: question, ritual: false, history: turns,
                                               memory: [], name: name, sign: sign)
            guard !Task.isCancelled else { return nil }
            if case .success(let text) = result {
                let parts = Self.teaserParts(from: text)
                if !parts.isEmpty {
                    self.teaser = .ready(parts)
                    return parts
                }
            }
            self.teaser = .failed
            return nil
        }
    }

    /// Chat bubbles for the first reading, with at least one bubble after the readable part,
    /// so there's always something left to unlock.
    static func teaserParts(from text: String) -> [String] {
        let parts = bubbles(from: text)
        guard parts.count == 1, let only = parts.first else { return parts }
        // One long bubble: keep its first sentence readable and lock the rest.
        if let end = only.firstIndex(where: { ".!?".contains($0) }), only.index(after: end) < only.endIndex {
            let first = String(only[...end]).trimmingCharacters(in: .whitespaces)
            let rest = String(only[only.index(after: end)...]).trimmingCharacters(in: .whitespaces)
            if !rest.isEmpty { return [first, rest] }
        }
        return parts
    }

    /// Whether this bubble of the first reading is locked.
    func teaserLocked(_ index: Int) -> Bool { !isPlus && index >= Self.teaserVisible }

    /// Opens the chat with the reading fetched during onboarding, waiting for it if it isn't in yet.
    private func deliverTeaser(_ task: Task<[String]?, Never>, as p: Psychic, question: String, note: String?) {
        teaserTask = nil
        ensureThread(p)
        if path.last != .chat(p.id) { path.append(.chat(p.id)) }
        threads[p.id, default: []].append(ChatMessage(role: .user, text: question, apiNote: note, seen: true))
        trackMessage(to: p, ritual: false)
        answeringFor = p.id
        typingFor = p.id
        Task {
            let parts = await task.value
            teaser = nil
            guard let parts else {
                // The early reading failed: ask again, the usual way.
                typingFor = nil
                respond(as: p, to: question, ritual: nil, locked: false, usedFree: false)
                return
            }
            for (i, part) in parts.enumerated() {
                threads[p.id, default: []].append(ChatMessage(role: .psychic, text: part, locked: teaserLocked(i) ? true : nil))
            }
            typingFor = nil
            answeringFor = nil
        }
    }

    /// A gap this long between messages starts a new visit.
    static let visitGap: TimeInterval = 6 * 60 * 60

    /// Starts a thread with a greeting, or greets the user again when they come back after a while.
    func ensureThread(_ p: Psychic) {
        guard let thread = threads[p.id], !thread.isEmpty else {
            threads[p.id] = [ChatMessage(role: .psychic, text: greeting(for: p))]
            Analytics.track(.visitStarted, ["psychic": p.id, "returning": "false"])
            return
        }
        // Messages saved before dates existed count as old.
        let last = thread.last?.date ?? .distantPast
        if Date().timeIntervalSince(last) > Self.visitGap {
            let name = userName.trimmingCharacters(in: .whitespaces)
            let text = Rituals.style(for: p.id).welcomeBack
                .replacingOccurrences(of: "{name}", with: name.isEmpty ? p.defaultName.capitalized : name)
            threads[p.id, default: []].append(ChatMessage(role: .psychic, text: text, startsVisit: true))
            Analytics.track(.visitStarted, ["psychic": p.id, "returning": "true"])
        }
    }

    /// Sends a question. `note` is extra context for Claude that isn't shown in the bubble.
    /// With `ritual` (or a question asking for a card), the psychic performs their ritual first.
    /// With a live server, cards are drawn by the server: `spread` lays out new cards, and while a spread is on
    /// the table, the next message turns its next card. Mirela's ritual and questions asking for cards draw too.
    func send(_ raw: String, to p: Psychic, note: String? = nil, ritual: Bool = false, spread: SpreadKind? = nil, free: Bool = false) {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, answeringFor == nil, !isLimitReached else { return }

        var user = ChatMessage(role: .user, text: text, apiNote: note)
        var performed: Ritual?
        var newSpread: SpreadKind?
        if note == nil, isLive {
            let asked = ritual ? nil : Self.requestedSpread(text)
            let table = ritual ? nil : spreadOnTable(for: p)
            if let chosen = spread ?? (ritual && Self.ritualDrawsCards(p) ? .single : nil) {
                newSpread = chosen
            } else if let table, asked == nil || Self.asksForNextCard(text) {
                // With cards still face down, any reply turns the next one.
                user.draw = DrawRequest(token: table.token, turn: table.cards.count + 1)
            } else {
                newSpread = asked
            }
            if let newSpread { user.draw = DrawRequest(spread: newSpread.rawValue) }
        }
        // Laying out a spread counts as a message; turning its next card is free, so a spread can always be finished.
        let turnsCard = user.draw?.token != nil
        let meter = free || turnsCard ? (locked: false, usedFree: false) : meterMessage()
        if note == nil, user.draw == nil, ritual || Self.wantsCard(text) {
            let result = Rituals.perform(for: p.id, sign: sign)
            performed = result.ritual
            user.apiNote = result.note
        }
        threads[p.id, default: []].append(user)
        trackMessage(to: p, ritual: performed != nil || newSpread != nil)
        if let performed {
            threads[p.id, default: []].append(ChatMessage(role: .psychic, text: Rituals.style(for: p.id).intro))
            threads[p.id, default: []].append(ChatMessage(role: .ritual, text: performed.detail, ritual: performed))
        }
        if let newSpread {
            let style = Rituals.style(for: p.id)
            let intro = newSpread == .single
                ? (Self.ritualDrawsCards(p) ? style.intro : p.cardIntro)
                : Self.fill(style.spreadIntro, count: newSpread.count)
            threads[p.id, default: []].append(ChatMessage(role: .psychic, text: intro))
        }
        respond(as: p, to: text, ritual: performed, locked: meter.locked, usedFree: meter.usedFree)
    }

    /// Lays out a spread with this psychic.
    func drawSpread(_ kind: SpreadKind, with p: Psychic) {
        send(kind.request, to: p, spread: kind)
    }

    /// Turns the next card of the spread on the table.
    func turnNextCard(with p: Psychic) {
        send("Turn the next card.", to: p)
    }

    /// Mirela's ritual is drawing a card, so with a live server it's a real draw.
    static func ritualDrawsCards(_ p: Psychic) -> Bool { p.id == "mirela" || !p.isBuiltIn }

    private static let numberWords = [1: "one", 2: "two", 3: "three", 4: "four", 5: "five"]

    /// Puts the number of cards into a spread intro, capitalised where it starts a sentence.
    static func fill(_ template: String, count: Int) -> String {
        let word = numberWords[count] ?? String(count)
        var out = template
        for start in ["{n}"] where out.hasPrefix(start) { out = word.capitalized + out.dropFirst(start.count) }
        for end in [". ", "! ", "? ", "… "] { out = out.replacingOccurrences(of: end + "{n}", with: end + word.capitalized) }
        // All-lowercase voices (Zephyr) stay lowercase.
        if template == template.lowercased() { return out.replacingOccurrences(of: "{n}", with: word).lowercased() }
        return out.replacingOccurrences(of: "{n}", with: word)
    }

    /// "Next", "turn", "flip": the user wants the next card of the spread on the table.
    static func asksForNextCard(_ text: String) -> Bool {
        let t = text.lowercased()
        return ["next", "turn", "flip", "go on", "continue"].contains(where: t.contains)
    }

    /// A spread in this visit with cards still face down, as of its latest turn.
    func spreadOnTable(for p: Psychic) -> CardSpread? {
        let thread = threads[p.id] ?? []
        guard let latest = thread[visitStart(in: thread)...].last(where: { $0.role == .spread })?.spread,
              !latest.isComplete else { return nil }
        return latest
    }

    /// The spread a question asks for, if it asks for cards: "three cards" lays out three, and so on.
    static func requestedSpread(_ text: String) -> SpreadKind? {
        guard wantsCard(text) || text.lowercased().contains("cards") else { return nil }
        let t = text.lowercased()
        if ["cross", "five", "5 cards", "celtic"].contains(where: t.contains) { return .cross }
        if ["three", "3 cards", "past present", "spread"].contains(where: t.contains) { return .three }
        return .single
    }

    /// Counts the message within the current visit, so analytics shows messages per visit.
    private func trackMessage(to p: Psychic, ritual: Bool) {
        let thread = threads[p.id] ?? []
        let visitStart = thread.lastIndex { $0.startsVisit == true } ?? 0
        let inVisit = thread[visitStart...].filter { $0.role == .user }.count
        let params = ["psychic": p.id, "messageInVisit": String(inVisit), "ritual": String(ritual),
                      "live": String(isLive), "daysSinceInstall": String(Analytics.daysSinceInstall)]
        if !defaults.bool(forKey: "sentFirstMessage") {
            defaults.set(true, forKey: "sentFirstMessage")
            Analytics.track(.firstMessageSent, params)
        }
        Analytics.track(.messageSent, params)
    }

    func performRitual(with p: Psychic) {
        send(Rituals.style(for: p.id).button, to: p, ritual: true)
    }

    /// Replies like a person texting: reads the message ("Seen"), types, and sends
    /// the reply as a few short bubbles at the psychic's own typing speed.
    /// A `locked` reply isn't fetched: a blurred stand-in is "typed" instead, and the real reply
    /// is fetched once Fate+ is unlocked (see `unlockPlus`), so locked replies cost nothing.
    private func respond(as p: Psychic, to question: String, ritual: Ritual?, locked: Bool, usedFree: Bool) {
        answeringFor = p.id
        Task { await reply(as: p, to: question, ritual: ritual != nil, locked: locked, usedFree: usedFree) }
    }

    private func reply(as p: Psychic, to question: String, ritual: Bool, locked: Bool, usedFree: Bool) async {
        let history = apiTurns(for: p)
        let memory = memoryNotes(for: p)
        let userMessageID = threads[p.id]?.last(where: { $0.role == .user })?.id
        let style = Rituals.style(for: p.id)
        answeringFor = p.id

        let name = userName.trimmingCharacters(in: .whitespaces)
        let sign = sign

        // A failed reply doesn't use up a free message or trigger the limit.
        func refund() {
            if usedFree, freeDay == Daily.dayKey() { freeUsed = max(0, freeUsed - 1) }
        }

        defer { answeringFor = nil; typingFor = nil }
        let started = Date()

        if locked, !isPlus {
            // No request is made: the psychic "reads" and "types", then the stand-in appears.
            try? await Task.sleep(for: .seconds(Double.random(in: style.readDelay)))
            if let userMessageID { update(p.id, userMessageID) { $0.seen = true } }
            try? await Task.sleep(for: .seconds(0.4))
            typingFor = p.id
            try? await Task.sleep(for: .seconds(Double.random(in: 1.5...3)))
            // Fate+ may have been unlocked while "typing": then fetch the real reply.
            if isPlus {
                typingFor = nil
                await reply(as: p, to: question, ritual: ritual, locked: false, usedFree: false)
                return
            }
            threads[p.id, default: []].append(ChatMessage(role: .psychic, text: Self.lockedReplyStandIn,
                                                          locked: true, awaitingReply: true))
            lockedDay = Daily.dayKey()
            Analytics.track(.replyLocked, ["psychic": p.id])
            return
        }

        // Cards drawn with this question are laid on the table as soon as the server sends them.
        let draw = userMessageID.flatMap { id in threads[p.id]?.first { $0.id == id }?.draw }
        var laidOut: UUID?
        let onCards: @MainActor (CardSpread, String) -> Void = { [weak self] spread, note in
            guard let self else { return }
            // Keep the note with the question, so later turns know which cards came up.
            if let userMessageID { self.update(p.id, userMessageID) { $0.apiNote = note } }
            let message = ChatMessage(role: .spread, text: spread.cards.last?.name ?? "", spread: spread)
            laidOut = message.id
            self.threads[p.id, default: []].append(message)
        }

        // Fetch the reply while the psychic "reads" the message.
        async let fetched = fetchReply(p, question: question, ritual: ritual || draw != nil,
                                       history: history, memory: memory, name: name, sign: sign,
                                       draw: draw, onCards: onCards)
        try? await Task.sleep(for: .seconds(Double.random(in: style.readDelay)))
        if let userMessageID { update(p.id, userMessageID) { $0.seen = true } }
        try? await Task.sleep(for: .seconds(0.4))
        typingFor = p.id

        switch await fetched {
        case .success(let text):
            let parts = Self.bubbles(from: text)
            guard !parts.isEmpty else {
                threads[p.id, default: []].append(ChatMessage(role: .psychic, text: "…the vision faded. Ask me again?", isError: true))
                refund()
                return
            }
            for (i, part) in parts.enumerated() {
                // Time to type this bubble; the first one counts time already spent waiting.
                var wait = min(max(Double(part.count) / style.typingSpeed, 0.6), 4.5)
                if i == 0 { wait -= Date().timeIntervalSince(started) - style.readDelay.lowerBound }
                typingFor = p.id
                if wait > 0 { try? await Task.sleep(for: .seconds(wait)) }
                threads[p.id, default: []].append(ChatMessage(role: .psychic, text: part))
                if i < parts.count - 1 {
                    typingFor = nil
                    try? await Task.sleep(for: .seconds(Double.random(in: 0.3...0.8)))
                }
            }
        case .failure(let error):
            // Cards the psychic never got to read go back: asking again draws or turns them afresh.
            if let laidOut {
                threads[p.id]?.removeAll { $0.id == laidOut }
                if let userMessageID { update(p.id, userMessageID) { $0.apiNote = nil } }
            }
            let note = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
            threads[p.id, default: []].append(ChatMessage(role: .psychic, text: note, isError: true))
            refund()
        }
    }

    /// Gets the whole reply from the server (or demo mode). It's shown bubble by bubble, not streamed.
    private func fetchReply(_ p: Psychic, question: String, ritual: Bool, history: [ReadingClient.Turn],
                            memory: [String], name: String, sign: String?, draw: DrawRequest? = nil,
                            onCards: @escaping @MainActor (CardSpread, String) -> Void = { _, _ in }) async -> Result<String, Error> {
        guard let client else { return .success(demoReply(p, question, ritual: ritual)) }
        let buffer = TextBuffer()
        do {
            try await client.stream(psychicID: p.id, userName: name, sign: sign, turns: history, memory: memory,
                                    mood: Daily.mood(for: p.id), draw: draw, onCards: onCards) { delta in buffer.text += delta }
            serverOnline = true
            return .success(buffer.text)
        } catch {
            return .failure(error)
        }
    }

    /// Splits a reply into chat bubbles at blank lines. At most 5; extras join the last one.
    static func bubbles(from text: String) -> [String] {
        var parts = text.components(separatedBy: "\n")
            .split(whereSeparator: { $0.trimmingCharacters(in: .whitespaces).isEmpty })
            .map { $0.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        if parts.count > 5 {
            let tail = parts[4...].joined(separator: " ")
            parts = Array(parts[..<4]) + [tail]
        }
        return parts
    }

    /// Collects streamed text on the main actor.
    private final class TextBuffer { var text = "" }

    private func update(_ psychicID: String, _ messageID: UUID, _ change: (inout ChatMessage) -> Void) {
        guard var thread = threads[psychicID], let i = thread.firstIndex(where: { $0.id == messageID }) else { return }
        change(&thread[i])
        threads[psychicID] = thread
    }

    // MARK: Conversation sent to the server
    // The psychic's instructions live on the server; the app sends only the chat.

    /// Index where the current visit starts; everything before it is an earlier visit.
    private func visitStart(in thread: [ChatMessage]) -> Int {
        thread.lastIndex(where: { $0.startsVisit == true }) ?? 0
    }

    /// Short notes about earlier visits, so the psychic can remember them. Most recent last.
    private func memoryNotes(for p: Psychic) -> [String] {
        let thread = threads[p.id] ?? []
        let earlier = thread[..<visitStart(in: thread)]
        let formatter = DateFormatter()
        formatter.dateFormat = "MMM d"
        var notes: [String] = []
        for (i, m) in earlier.enumerated() where m.role == .user && !m.isError {
            var note = ""
            if let date = m.date { note += formatter.string(from: date) + ": " }
            note += "asked \"\(m.text.prefix(140))\""
            // Include the ritual result that answered this question, if there was one.
            let answer = earlier[(i + 1)...].prefix(while: { $0.role != .user })
            if let ritual = answer.first(where: { $0.role == .ritual })?.ritual {
                note += " (ritual result: \(ritual.title))"
            }
            if let spread = answer.last(where: { $0.role == .spread })?.spread {
                let cards = spread.cards.map { $0.reversed ? "\($0.name) reversed" : $0.name }
                note += " (cards: \(cards.joined(separator: ", ")))"
            }
            notes.append(note)
        }
        return Array(notes.suffix(8))
    }

    /// Converts the current visit into alternating user/assistant turns that start and end on a user turn.
    private func apiTurns(for p: Psychic) -> [ReadingClient.Turn] {
        var turns: [ReadingClient.Turn] = []
        func push(_ role: String, _ text: String) {
            guard !text.isEmpty else { return }
            if let last = turns.last, last.role == role {
                turns[turns.count - 1] = .init(role: role, content: last.content + "\n\n" + text)
            } else {
                turns.append(.init(role: role, content: text))
            }
        }
        let all = threads[p.id] ?? []
        let thread = Array(all[visitStart(in: all)...].suffix(30))
        // A locked stand-in isn't something the psychic said.
        for (i, m) in thread.enumerated() where !m.isError && m.awaitingReply != true {
            // Drop a question whose reply failed, so it isn't answered again later.
            if m.role == .user,
               let reply = thread[(i + 1)...].first(where: { $0.role == .psychic && !$0.text.isEmpty }),
               reply.isError,
               !thread[(i + 1)...].prefix(while: { $0.id != reply.id }).contains(where: { $0.role == .user }) {
                continue
            }
            switch m.role {
            case .user: push("user", m.apiNote.map { m.text + "\n\n" + $0 } ?? m.text)
            case .psychic: push("assistant", m.text)
            case .card, .ritual, .spread: break
            }
        }
        // Lines shown after the question (like "Pulling one card…") aren't part of what Claude answers.
        while turns.last?.role == "assistant" { turns.removeLast() }
        if turns.first?.role == "assistant" {
            turns.insert(.init(role: "user", content: "(The user opens a reading with you.)"), at: 0)
        }
        return turns
    }

    // MARK: Demo mode

    static func wantsCard(_ text: String) -> Bool {
        let t = text.lowercased()
        return t.contains("tarot") || t.contains("draw") || t.contains(" card")
    }

    #if DEBUG
    /// Testing aid: pretends every saved message is a day older, so the next visit triggers memory.
    func ageReadingsByOneDay() {
        threads = threads.mapValues { $0.map { m in
            var m = m
            m.date = (m.date ?? Date()).addingTimeInterval(-86_400)
            return m
        } }
    }
    #endif

    private func demoReply(_ p: Psychic, _ text: String, ritual: Bool) -> String {
        let t = text.lowercased()
        if ritual { return "This card is speaking straight to you. Sit with it tonight. (Demo reply: set a server address in Settings for live readings.)" }
        let pool: [String]
        let topic: String
        if ["love", "crush", "date", "partner", "relationship", "heart", " ex", "the one", "marr"].contains(where: t.contains) {
            pool = p.love; topic = "love"
        } else if ["job", "work", "career", "boss", "money", "raise", "quit", "project", "business"].contains(where: t.contains) {
            pool = p.work; topic = "work"
        } else {
            pool = p.general; topic = "general"
        }
        if pool.isEmpty { return "Ask me again when you're back online. (Demo reply: set a server address in Settings for live readings.)" }
        let key = p.id + topic
        let n = demoTurn[key, default: 0]
        demoTurn[key] = n + 1
        return pool[n % pool.count]
    }

    // MARK: Persistence

    private func saveThreads() {
        // Keep the store small: never persist an in-progress (empty) reply.
        let clean = threads.mapValues { $0.filter { !($0.role == .psychic && $0.text.isEmpty) } }
        if let data = try? JSONEncoder().encode(clean) { defaults.set(data, forKey: "threads") }
    }
}
