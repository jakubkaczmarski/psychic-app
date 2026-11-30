import SwiftUI

extension View {
    /// The list of reasons shown when someone is reported.
    func reportDialog(_ title: String, isPresented: Binding<Bool>, onPick: @escaping (ReportReason) -> Void) -> some View {
        confirmationDialog(title, isPresented: isPresented, titleVisibility: .visible) {
            ForEach(ReportReason.allCases) { reason in
                Button(reason.title) { onPick(reason) }
            }
        } message: {
            Text("We look at every report. The person isn't told who sent it.")
        }
    }
}

/// Your friends: who has turned today's card, invitations to read together, and the way to add someone.
struct FriendsView: View {
    @EnvironmentObject var app: AppState
    @ObservedObject private var nearby = Nearby.shared
    @State private var showSignIn = false
    @State private var loading = false
    @State private var problem: String?
    @State private var notice: String?
    @State private var inviteLink: URL?
    @State private var makingLink = false
    @State private var reporting: Friend?
    @State private var blocking: Friend?
    @State private var removing: Friend?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                OnboardingHeader(
                    eyebrow: "Friends",
                    title: "Your circle",
                    subtitle: "See each other's card of the day once you've both turned yours, and start a reading for two in one tap."
                )

                if app.account == nil {
                    signedOut
                } else {
                    if let problem { PairNotice(text: problem) }
                    if let notice {
                        Label(notice, systemImage: "checkmark.circle")
                            .font(.system(size: 15))
                            .foregroundStyle(Theme.textSoft)
                    }
                    if let list = app.friends {
                        if !list.incoming.isEmpty { incoming(list.incoming) }
                        friends(list.friends)
                        addFriend
                        // The one line that hints at holding two phones together. Switching it on is what
                        // makes iOS ask about nearby devices; nothing else in the app mentions it.
                        Toggle("Let As Fate notice friends nearby", isOn: $nearby.isOn)
                            .font(.system(size: 16))
                            .foregroundStyle(Theme.textSoft)
                            .tint(Theme.gold)
                            .padding(.horizontal, 16)
                            .frame(minHeight: 52)
                            .cardSurface()
                        if !list.blocked.isEmpty { blocked(list.blocked) }
                    } else if problem == nil {
                        HStack(spacing: 10) {
                            TypingDots()
                            Text("Finding your friends…").font(.system(size: 15)).foregroundStyle(Theme.muted)
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.top, 40)
                    }
                }
            }
            .padding(.horizontal, 20)
            .padding(.top, 8)
            .padding(.bottom, 28)
            .frame(maxWidth: 560)
            .frame(maxWidth: .infinity)
        }
        .refreshable { await load() }
        .background(NightSky().ignoresSafeArea())
        .navigationBarTitleDisplayMode(.inline)
        .toolbarBackground(Night.skyTop, for: .navigationBar)
        .sheet(isPresented: $showSignIn) { SignInSheet { Task { await load() } } }
        .task(id: app.account?.id) { await load() }
        .reportDialog("Report \(reporting?.name ?? "this person")?", isPresented: Binding(get: { reporting != nil }, set: { if !$0 { reporting = nil } })) { reason in
            guard let friend = reporting else { return }
            act("Thank you. We'll look at your report about \(friend.name).") { try await app.report(friendID: friend.id, reason: reason) }
        }
        .confirmationDialog("Block \(blocking?.name ?? "this person")?", isPresented: Binding(get: { blocking != nil }, set: { if !$0 { blocking = nil } }), titleVisibility: .visible) {
            Button("Block", role: .destructive) {
                guard let friend = blocking else { return }
                act("\(friend.name) is blocked.") { try await app.block(friendID: friend.id) }
            }
        } message: {
            Text("You stop being friends, and neither of you can invite the other again. They aren't told.")
        }
        .confirmationDialog("Remove \(removing?.name ?? "this friend")?", isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } }), titleVisibility: .visible) {
            Button("Remove friend", role: .destructive) {
                guard let friend = removing else { return }
                act(nil) { try await app.removeFriend(friend) }
            }
        } message: {
            Text("You can add each other again later.")
        }
    }

    // MARK: Pieces

    private var signedOut: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Friends need an account, so your friends can find you and your card of the day can find them.")
                .font(.system(size: 16))
                .foregroundStyle(Theme.textSoft)
                .fixedSize(horizontal: false, vertical: true)
            Button("Sign in") { showSignIn = true }
                .buttonStyle(GoldButtonStyle())
        }
        .padding(16)
        .cardSurface(strong: true)
    }

    private func incoming(_ invitations: [IncomingPair]) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            EyebrowText("Waiting for you")
            ForEach(invitations) { invitation in
                VStack(alignment: .leading, spacing: 12) {
                    PersonAvatar(name: invitation.inviterName, avatar: invitation.inviterAvatar, photo: invitation.inviterPhoto, size: 40)
                    Text("\(invitation.inviterName) drew a card and saved one for you")
                        .font(Theme.display(20))
                        .foregroundStyle(Theme.textBright)
                        .fixedSize(horizontal: false, vertical: true)
                    Text(invitation.question.isEmpty ? "A reading about \(invitation.theme.about)." : "“\(invitation.question)”")
                        .font(.system(size: 15))
                        .foregroundStyle(Theme.muted)
                        .fixedSize(horizontal: false, vertical: true)
                    Button("Draw my card") { app.path.append(.pairJoin(invitation.code)) }
                        .buttonStyle(GoldButtonStyle())
                }
                .padding(16)
                .frame(maxWidth: .infinity, alignment: .leading)
                .cardSurface(strong: true)
            }
        }
    }

    @ViewBuilder private func friends(_ list: [Friend]) -> some View {
        if list.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                Text("No friends yet").font(Theme.display(22)).foregroundStyle(Theme.textBright)
                Text("Anyone you finish a reading for two with becomes a friend. Or send your link below.")
                    .font(.system(size: 15))
                    .foregroundStyle(Theme.muted)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .cardSurface()
        } else {
            VStack(alignment: .leading, spacing: 10) {
                EyebrowText(list.count == 1 ? "1 friend" : "\(list.count) friends")
                ForEach(list) { friend in row(friend) }
            }
        }
    }

    private func row(_ friend: Friend) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .top, spacing: 14) {
                if let card = friend.card {
                    MiniTarotCard(card: card, width: 46)
                } else {
                    TarotBack().frame(width: 46, height: 46 / TarotArt.aspect).opacity(0.75)
                }
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 8) {
                        PersonAvatar(name: friend.name, avatar: friend.avatar, photo: friend.photo, size: 28)
                        Text(friend.name).font(Theme.display(21)).foregroundStyle(Theme.textBright)
                    }
                    if let card = friend.card {
                        Text("Today: \(card.name)").font(.system(size: 15, weight: .medium)).foregroundStyle(Theme.gold)
                        Text(card.meaning)
                            .font(.system(size: 14))
                            .foregroundStyle(Theme.muted)
                            .fixedSize(horizontal: false, vertical: true)
                    } else {
                        Text(app.revealedToday ? "Hasn't turned today's card yet." : "Turn your card of the day to see theirs.")
                            .font(.system(size: 14))
                            .foregroundStyle(Theme.muted)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                Spacer(minLength: 0)
                Menu {
                    Button("Report…", systemImage: "exclamationmark.bubble") { reporting = friend }
                    Button("Block", systemImage: "hand.raised") { blocking = friend }
                    Button("Remove friend", systemImage: "person.badge.minus", role: .destructive) { removing = friend }
                } label: {
                    Image(systemName: "ellipsis")
                        .font(.system(size: 17))
                        .foregroundStyle(Theme.muted)
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .accessibilityLabel("More about \(friend.name)")
            }
            Button { app.path.append(.pairWith(friend.id)) } label: {
                Text("Read together")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(Theme.gold)
                    .frame(maxWidth: .infinity, minHeight: 46)
                    .overlay(Theme.chip.stroke(Theme.gold, lineWidth: 1))
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .cardSurface()
    }

    private var addFriend: some View {
        VStack(alignment: .leading, spacing: 12) {
            EyebrowText("Add a friend")
            if let inviteLink {
                ShareLink(item: inviteLink, message: Text("Add me on As Fate and we can read the cards together.")) {
                    Text("Send your link")
                }
                .buttonStyle(GoldButtonStyle())
                Text("Whoever opens it and taps Add becomes your friend. It works for 30 days.")
                    .font(.system(size: 14)).foregroundStyle(Theme.muted)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                Button(makingLink ? "Making your link…" : "Make my link") { makeLink() }
                    .buttonStyle(GoldButtonStyle())
                    .disabled(makingLink)
            }
        }
    }

    private func blocked(_ people: [BlockedPerson]) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            EyebrowText("Blocked")
            ForEach(people) { person in
                HStack {
                    Text(person.name).font(.system(size: 16)).foregroundStyle(Theme.textSoft)
                    Spacer()
                    Button("Unblock") { act(nil) { try await app.unblock(person) } }
                        .font(.system(size: 15, weight: .medium))
                        .foregroundStyle(Theme.gold)
                        .frame(minHeight: 44)
                }
                .padding(.horizontal, 16)
                .cardSurface()
            }
        }
    }

    // MARK: Actions

    private func load() async {
        guard app.account != nil, !loading else { return }
        loading = true
        do {
            try await app.refreshFriends()
            problem = nil
        } catch {
            problem = error.localizedDescription
        }
        loading = false
    }

    private func makeLink() {
        makingLink = true
        Task {
            do { inviteLink = try await app.makeFriendLink() } catch { problem = error.localizedDescription }
            makingLink = false
        }
    }

    /// Runs one action and says how it went.
    private func act(_ done: String?, _ action: @escaping () async throws -> Void) {
        problem = nil
        notice = nil
        Task {
            do {
                try await action()
                notice = done
            } catch {
                problem = error.localizedDescription
            }
        }
    }
}

/// An "add me" link, opened: shows who it is from and adds them.
struct FriendInviteView: View {
    @EnvironmentObject var app: AppState
    let code: String
    @State private var name: String?
    @State private var problem: String?
    @State private var closed = false
    @State private var working = false
    @State private var showSignIn = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                if let name {
                    OnboardingHeader(
                        eyebrow: "A friend",
                        title: "\(name) wants to read the cards with you",
                        subtitle: "Add each other to see each other's card of the day and start a reading for two in one tap."
                    )
                    if let problem { PairNotice(text: problem) }
                    Button(working ? "Adding…" : "Add \(name)") { add() }
                        .buttonStyle(GoldButtonStyle())
                        .disabled(working)
                } else if closed {
                    OnboardingHeader(eyebrow: "A friend", title: "This link can't be opened",
                                     subtitle: problem ?? "Ask your friend to send a new one.")
                } else {
                    HStack(spacing: 10) {
                        TypingDots()
                        Text("Opening the link…").font(.system(size: 15)).foregroundStyle(Theme.muted)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.top, 80)
                }
            }
            .padding(.horizontal, 20)
            .padding(.top, 8)
            .padding(.bottom, 24)
            .frame(maxWidth: 560)
            .frame(maxWidth: .infinity)
        }
        .background(NightSky().ignoresSafeArea())
        .navigationBarTitleDisplayMode(.inline)
        .toolbarBackground(Night.skyTop, for: .navigationBar)
        .sheet(isPresented: $showSignIn) { SignInSheet { add() } }
        .task {
            do {
                name = try await app.friendInviteName(code: code)
            } catch {
                problem = error.localizedDescription
                closed = true
            }
        }
    }

    private func add() {
        guard app.account != nil else {
            showSignIn = true
            return
        }
        problem = nil
        working = true
        Task {
            do {
                try await app.acceptFriendInvite(code: code)
                app.replaceTop(with: .friends)
            } catch {
                problem = error.localizedDescription
                if app.account == nil { showSignIn = true }
            }
            working = false
        }
    }
}
