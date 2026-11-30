import SwiftUI

extension AppState {
    /// Swaps the screen on top for another, so Back doesn't return to a step that is finished.
    func replaceTop(with route: Route) {
        var next = path
        if !next.isEmpty { next.removeLast() }
        next.append(route)
        path = next
    }
}

/// A labelled one-line text field in the app's style.
struct PairField: View {
    let label: String
    let prompt: String
    @Binding var text: String

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(label)
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(Theme.textSoft)
            TextField("", text: $text, prompt: Text(prompt).foregroundColor(Theme.faint))
                .padding(.horizontal, 18)
                .frame(height: 52)
                .background(Theme.surface, in: RoundedRectangle(cornerRadius: Theme.radius))
                .overlay(RoundedRectangle(cornerRadius: Theme.radius).stroke(Theme.borderStrong, lineWidth: 1))
                .foregroundStyle(Theme.textBright)
                .accessibilityLabel(label)
        }
    }
}

/// A problem, said plainly, in a bordered box.
struct PairNotice: View {
    let text: String
    var body: some View {
        Label(text, systemImage: "exclamationmark.circle")
            .font(.system(size: 15))
            .foregroundStyle(Theme.textBright)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(14)
            .background(Theme.surfaceRaised, in: RoundedRectangle(cornerRadius: Theme.radius))
            .overlay(RoundedRectangle(cornerRadius: Theme.radius).stroke(Theme.gold.opacity(0.6), lineWidth: 1))
    }
}

/// Start a reading for two: pick what it's about, draw your card, and get an invitation to send.
/// Also where someone who was given a code by hand types it in.
struct PairStartView: View {
    @EnvironmentObject var app: AppState
    /// Set by "Read together": the reading is addressed to this friend, who finds it in the app.
    var friendID: String? = nil
    @State private var theme: PairTheme = .friendship
    @State private var question = ""
    @State private var name = ""
    @State private var code = ""
    @State private var enteringCode = false
    @State private var working = false
    @State private var problem: String?
    @State private var showPaywall = false
    @State private var showSignIn = false

    private var psychic: Psychic { app.matchedPsychic }
    private var friend: Friend? { app.friends?.friends.first { $0.id == friendID } }
    private var trimmedName: String { name.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var trimmedQuestion: String { question.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var ready: Bool { !trimmedName.isEmpty && (theme != .question || !trimmedQuestion.isEmpty) }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                OnboardingHeader(
                    eyebrow: "A reading for two",
                    title: friend.map { "Read with \($0.name)" } ?? "Read with a friend",
                    subtitle: friend.map { "You draw a card now, and \($0.name) finds your invitation in the app. \(psychic.short) reads the two together." }
                        ?? "You each draw one card, whenever suits you. \(psychic.short) reads the two together, and you both get the same reading."
                )

                VStack(alignment: .leading, spacing: 10) {
                    Text("What is it about?")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(Theme.textSoft)
                    ForEach(PairTheme.allCases) { option in
                        OptionRow(symbol: option.symbol, label: option.title, selected: theme == option) { theme = option }
                    }
                }

                if theme == .question {
                    PairField(label: "Your question", prompt: "Should we move in together?", text: $question)
                        .onChange(of: question) { _, new in if new.count > 300 { question = String(new.prefix(300)) } }
                }

                PairField(label: "Your first name, so \(psychic.short) can tell you apart", prompt: "Your first name", text: $name)
                    .textContentType(.givenName)

                VStack(alignment: .leading, spacing: 8) {
                    Text("How your friend sees you")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(Theme.textSoft)
                    AvatarPicker(selection: $app.avatarID, name: trimmedName) { app.uploadAvatarPhoto() }
                }

                if let next = app.nextFreePairStart {
                    Text("Your next free reading for two opens \(next.formatted(.dateTime.weekday(.wide).day().month())). Fate+ has no limit.")
                        .font(.system(size: 14))
                        .foregroundStyle(Theme.muted)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if let problem { PairNotice(text: problem) }

                if friendID == nil { codeEntry }
            }
            .padding(.horizontal, 20)
            .padding(.top, 8)
            .padding(.bottom, 24)
            .frame(maxWidth: 560)
            .frame(maxWidth: .infinity)
        }
        .scrollDismissesKeyboard(.interactively)
        .background(NightSky().ignoresSafeArea())
        .navigationBarTitleDisplayMode(.inline)
        .toolbarBackground(Night.skyTop, for: .navigationBar)
        .toolbar {
            if friendID == nil {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Friends") { app.path.append(.friends) }
                        .foregroundStyle(Theme.gold)
                }
            }
        }
        .safeAreaInset(edge: .bottom) {
            OnboardingFooter {
                Button(working ? "Drawing…" : "Draw my card") { draw() }
                    .buttonStyle(GoldButtonStyle())
                    .disabled(!ready || working)
                    .opacity(ready ? 1 : 0.45)
                    .frame(maxWidth: 520)
            }
        }
        .sheet(isPresented: $showPaywall) {
            PaywallView(psychic: psychic, goal: app.onboardingGoal,
                        name: app.userName.trimmingCharacters(in: .whitespaces), source: "pair") { showPaywall = false }
        }
        .sheet(isPresented: $showSignIn) { SignInSheet { draw() } }
        .onAppear { if name.isEmpty { name = app.userName } }
    }

    /// For someone who was read a code or has the app but opened the link elsewhere.
    private var codeEntry: some View {
        VStack(alignment: .leading, spacing: 12) {
            if enteringCode {
                PairField(label: "The code your friend sent", prompt: "6 letters and digits", text: $code)
                    .textInputAutocapitalization(.characters)
                    .autocorrectionDisabled()
                    .font(.system(size: 20, weight: .semibold, design: .monospaced))
                    .onChange(of: code) { _, new in
                        let clean = PairLink.clean(new)
                        if clean != new { code = clean }
                    }
                Button("Join their reading") { app.replaceTop(with: .pairJoin(code)) }
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(Theme.gold)
                    .frame(maxWidth: .infinity, minHeight: 48)
                    .overlay(Theme.chip.stroke(Theme.gold, lineWidth: 1))
                    .disabled(code.count != PairLink.codeLength)
                    .opacity(code.count == PairLink.codeLength ? 1 : 0.45)
            } else {
                Button("I have a code from a friend") { withAnimation { enteringCode = true } }
                    .font(.system(size: 16, weight: .medium))
                    .foregroundStyle(Theme.gold)
                    .frame(minHeight: 44)
            }
        }
        .padding(.top, 4)
    }

    private func draw() {
        guard app.nextFreePairStart == nil else {
            showPaywall = true
            return
        }
        guard app.canReadWithFriends else {
            showSignIn = true
            return
        }
        problem = nil
        working = true
        Task {
            do {
                let pair = try await app.startPair(name: trimmedName, theme: theme, question: theme == .question ? trimmedQuestion : "",
                                                   friendID: friendID)
                app.replaceTop(with: .pair(pair.id))
            } catch {
                problem = error.localizedDescription
                // The server ended the session: ask to sign in again, then carry on.
                if !app.canReadWithFriends { showSignIn = true }
            }
            working = false
        }
    }
}

/// Join a friend's reading from an invite link or a typed code: see who invited you, then draw your card.
struct PairJoinView: View {
    @EnvironmentObject var app: AppState
    let code: String
    @State private var invite: PairInvite?
    @State private var name = ""
    @State private var working = false
    @State private var problem: String?
    /// The invitation itself can't be used (wrong code, expired, taken), as opposed to a failed attempt to join.
    @State private var closed = false
    @State private var showSignIn = false
    @State private var showReport = false
    @State private var reported = false

    private var trimmedName: String { name.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                if let invite {
                    let psychic = Catalog.psychic(invite.psychicId)
                    OnboardingHeader(
                        eyebrow: "A reading for two",
                        title: "\(invite.inviter.name) drew a card and saved one for you",
                        subtitle: "It's a reading about \(invite.theme.about). Draw your card and \(psychic.short) reads the two together."
                    )
                    if !invite.question.isEmpty {
                        VStack(alignment: .leading, spacing: 6) {
                            EyebrowText("\(invite.inviter.name) asks")
                            Text("“\(invite.question)”")
                                .font(Theme.display(21))
                                .foregroundStyle(Theme.textBright)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        .padding(16)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .cardSurface()
                    }
                    HStack(spacing: 12) {
                        PersonAvatar(name: invite.inviter.name, avatar: invite.inviter.avatar, photo: invite.inviter.photo, size: 44)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(invite.inviter.name).font(Theme.display(19)).foregroundStyle(Theme.textBright)
                            Text("Invited you").font(.system(size: 14)).foregroundStyle(Theme.muted)
                        }
                    }
                    HStack(spacing: 12) {
                        AvatarView(psychic: psychic, size: 44)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(psychic.name).font(Theme.display(19)).foregroundStyle(Theme.textBright)
                            Text(psychic.specialty).font(.system(size: 14)).foregroundStyle(Theme.muted)
                        }
                    }
                    PairField(label: "Your first name", prompt: "Your first name", text: $name)
                        .textContentType(.givenName)
                    VStack(alignment: .leading, spacing: 8) {
                        Text("How \(invite.inviter.name) sees you")
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(Theme.textSoft)
                        AvatarPicker(selection: $app.avatarID, name: trimmedName) { app.uploadAvatarPhoto() }
                    }
                    if let problem { PairNotice(text: problem) }
                    if reported {
                        Text("Thank you. We'll look at this invitation.")
                            .font(.system(size: 14)).foregroundStyle(Theme.muted)
                    } else {
                        Button("Report this invitation") { showReport = true }
                            .font(.system(size: 14))
                            .foregroundStyle(Theme.muted)
                            .frame(minHeight: 44)
                    }
                } else if closed {
                    OnboardingHeader(eyebrow: "A reading for two", title: "This invitation can't be opened",
                                     subtitle: problem ?? "Ask your friend to send a new one.")
                    Button("Start your own reading") { app.replaceTop(with: .pairStart) }
                        .buttonStyle(GoldButtonStyle())
                } else {
                    HStack(spacing: 10) {
                        TypingDots()
                        Text("Finding your invitation…").font(.system(size: 15)).foregroundStyle(Theme.muted)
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
        .scrollDismissesKeyboard(.interactively)
        .background(NightSky().ignoresSafeArea())
        .navigationBarTitleDisplayMode(.inline)
        .toolbarBackground(Night.skyTop, for: .navigationBar)
        .safeAreaInset(edge: .bottom) {
            if invite != nil {
                OnboardingFooter {
                    Button(working ? "Drawing…" : "Draw my card") { join() }
                        .buttonStyle(GoldButtonStyle())
                        .disabled(trimmedName.isEmpty || working)
                        .opacity(trimmedName.isEmpty ? 0.45 : 1)
                        .frame(maxWidth: 520)
                }
            }
        }
        .sheet(isPresented: $showSignIn) { SignInSheet { join() } }
        .reportDialog("Report this invitation?", isPresented: $showReport) { reason in
            Task {
                do {
                    try await app.report(pairCode: code, reason: reason)
                    reported = true
                } catch {
                    problem = error.localizedDescription
                }
            }
        }
        .task { await load() }
    }

    private func load() async {
        if name.isEmpty { name = app.userName }
        do {
            switch try await app.lookUpPair(code: code) {
            case .mine(let pair): app.replaceTop(with: .pair(pair.id))
            case .invite(let found): invite = found
            }
        } catch {
            problem = error.localizedDescription
            closed = true
        }
    }

    private func join() {
        guard app.canReadWithFriends else {
            showSignIn = true
            return
        }
        problem = nil
        working = true
        Task {
            do {
                let pair = try await app.joinPair(code: code, name: trimmedName)
                app.replaceTop(with: .pair(pair.id))
            } catch {
                problem = error.localizedDescription
                if !app.canReadWithFriends { showSignIn = true }
            }
            working = false
        }
    }
}
