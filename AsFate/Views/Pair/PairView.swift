import SwiftUI

/// One card of a reading for two: face down until it has been drawn and turned.
struct PairCardView: View {
    /// nil while the other person hasn't drawn yet.
    let card: DrawnCard?
    var playing = false
    var faceUp = true

    private var shown: Bool { card != nil && faceUp }

    var body: some View {
        ZStack {
            // Each deck keeps its own back: the tarot one from the card of the day, the playing-card one from spreads.
            Group {
                if playing { CardBack() } else { TarotBack() }
            }
            .opacity(shown ? 0 : 1)
            if let card {
                Group {
                    if playing { PlayingCardFace(card: card) } else { TarotArt(card: card.tarotCard, compact: true) }
                }
                .rotationEffect(.degrees(card.reversed ? 180 : 0))
                .opacity(shown ? 1 : 0)
            }
        }
        .rotation3DEffect(.degrees(shown ? 0 : 180), axis: (x: 0, y: 1, z: 0), perspective: 0.45)
        .accessibilityHidden(true)
    }
}

/// A reading for two this phone is part of: the invitation while waiting for the friend, then both cards
/// and the psychic's reading of the pair.
struct PairView: View {
    @EnvironmentObject var app: AppState
    @Environment(\.scenePhase) private var scenePhase
    let id: String
    @State private var turned = false
    @State private var shareImage: Image?
    @State private var confirmDelete = false
    @State private var showReport = false
    @State private var confirmBlock = false
    @State private var notice: String?
    /// iOS hasn't been asked about notifications yet: offer to, while waiting for the friend.
    @State private var canAskToNotify = false

    /// From this width up (an unfolded iPhone Duo on its side) the cards sit on the left page and the reading on the right.
    private static let spreadWidth: CGFloat = 760

    var body: some View {
        Group {
            if let pair = app.pairReading(id) {
                content(pair)
            } else {
                Text("This reading is no longer on this phone.")
                    .font(.system(size: 16)).foregroundStyle(Theme.muted)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .background(NightSky().ignoresSafeArea())
        .navigationBarTitleDisplayMode(.inline)
        .toolbarBackground(Night.skyTop, for: .navigationBar)
    }

    private func content(_ pair: PairReading) -> some View {
        let psychic = Catalog.psychic(pair.psychicId)
        return GeometryReader { geo in
            let spread = geo.size.width >= Self.spreadWidth
            ScrollView {
                Group {
                    if spread {
                        HStack(alignment: .top, spacing: 30) {
                            cards(pair, cardWidth: 128)
                                .frame(width: (geo.size.width - 40 - 30) * 0.4)
                            VStack(alignment: .leading, spacing: 22) {
                                header(pair, psychic)
                                detail(pair, psychic)
                            }
                        }
                    } else {
                        VStack(alignment: .leading, spacing: 24) {
                            header(pair, psychic)
                            cards(pair, cardWidth: 118)
                            detail(pair, psychic)
                        }
                        .frame(maxWidth: 560)
                        .frame(maxWidth: .infinity)
                    }
                }
                .padding(.horizontal, 20)
                .padding(.top, 8)
                .padding(.bottom, 28)
            }
            .refreshable { await app.refreshPair(id) }
        }
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    if pair.other != nil {
                        Button("Report \(pair.other?.name ?? "")…", systemImage: "exclamationmark.bubble") { showReport = true }
                        if app.account != nil {
                            Button("Block \(pair.other?.name ?? "")", systemImage: "hand.raised") { confirmBlock = true }
                        }
                    }
                    Button("Remove from this phone", systemImage: "trash", role: .destructive) { confirmDelete = true }
                } label: {
                    Image(systemName: "ellipsis.circle").foregroundStyle(Theme.gold)
                }
                .accessibilityLabel("More")
            }
        }
        .confirmationDialog("Remove this reading from this phone?", isPresented: $confirmDelete, titleVisibility: .visible) {
            Button("Remove", role: .destructive) {
                app.deletePair(id)
                if !app.path.isEmpty { app.path.removeLast() }
            }
        } message: {
            Text(pair.other == nil ? "The invitation stops working for you, and can't be brought back."
                 : "\(pair.other?.name ?? "Your friend") keeps their copy.")
        }
        .reportDialog("Report \(pair.other?.name ?? "this person")?", isPresented: $showReport) { reason in
            Task {
                do {
                    try await app.report(pairCode: pair.code, reason: reason)
                    notice = "Thank you. We'll look at your report."
                } catch {
                    notice = error.localizedDescription
                }
            }
        }
        .confirmationDialog("Block \(pair.other?.name ?? "this person")?", isPresented: $confirmBlock, titleVisibility: .visible) {
            Button("Block", role: .destructive) {
                Task {
                    do {
                        try await app.block(pair: pair)
                        if !app.path.isEmpty { app.path.removeLast() }
                    } catch {
                        notice = error.localizedDescription
                    }
                }
            }
        } message: {
            Text("You stop being friends, neither of you can invite the other again, and this reading is removed from this phone. They aren't told.")
        }
        .onAppear {
            withAnimation(.spring(response: 0.7, dampingFraction: 0.75).delay(0.25)) { turned = true }
        }
        // While a friend or the psychic is still to come, keep asking: quickly once the psychic is writing.
        .task(id: pair.status) {
            while !Task.isCancelled, app.pairReading(id)?.isOpen == true {
                await app.refreshPair(id)
                try? await Task.sleep(for: .seconds(pair.status == .reading ? 4 : 15))
            }
        }
        .task(id: pair.reading) { renderShareImage(pair, psychic) }
        .task { canAskToNotify = await Push.undecided() }
        .task { await app.refreshPair(id, evenIfDone: true) }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { Task { await app.refreshPair(id) } }
        }
        .sensoryFeedback(.success, trigger: pair.status == .done)
    }

    // MARK: Pieces

    private func header(_ pair: PairReading, _ psychic: Psychic) -> some View {
        let friend = pair.other?.name ?? "your friend"
        let title: String
        let subtitle: String
        switch pair.status {
        case .waiting:
            title = pair.invited.map { "Your card is drawn. Now \($0)'s." } ?? "Your card is drawn. Now your friend's."
            subtitle = pair.invited.map { "\(psychic.short) reads the two cards together once \($0) has drawn theirs." }
                ?? "Send the invitation. \(psychic.short) reads the two cards together once your friend has drawn theirs."
        case .reading:
            title = "\(psychic.short) is reading your two cards"
            subtitle = "You and \(friend) get the same reading. It takes a moment."
        case .done:
            title = "\(pair.inviter.name) & \(pair.friend?.name ?? "")"
            subtitle = pair.question.isEmpty ? "A reading about \(pair.theme.about)." : "“\(pair.question)”"
        case .failed:
            title = "The reading didn't come through"
            subtitle = "\(psychic.short) couldn't finish this one. Both cards are below; start a new reading to try again."
        case .expired:
            title = "This invitation ran out"
            subtitle = "Nobody joined within a week. Your card is still here; start a new reading to send another."
        }
        return OnboardingHeader(eyebrow: "For two · \(pair.theme.title)", title: title, subtitle: subtitle)
    }

    private func cards(_ pair: PairReading, cardWidth: CGFloat) -> some View {
        HStack(alignment: .top, spacing: 16) {
            person(pair.inviter, name: pair.inviter.name, avatar: pair.inviter.avatar, photo: pair.inviter.photo, label: pair.isInviter ? "You" : pair.inviter.name, pair: pair, width: cardWidth)
            person(pair.friend, name: pair.friend?.name ?? pair.invited, avatar: pair.friend?.avatar, photo: pair.friend?.photo, label: pair.isInviter ? (pair.friend?.name ?? pair.invited ?? "Your friend") : "You", pair: pair, width: cardWidth)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 20)
        .padding(.horizontal, 12)
        .background(Night.panel)
        .overlay(Rectangle().stroke(Night.gold, lineWidth: 0.8))
        .overlay(Rectangle().inset(by: 4).stroke(Night.gold.opacity(0.3), lineWidth: 0.8))
    }

    /// One of the two: their avatar and name over the card they drew. `name` is nil until someone has joined.
    private func person(_ person: PairPerson?, name: String?, avatar: String?, photo: String?, label: String, pair: PairReading, width: CGFloat) -> some View {
        VStack(spacing: 10) {
            if let name {
                PersonAvatar(name: name, avatar: avatar, photo: photo, size: 46)
            } else {
                Circle()
                    .strokeBorder(style: StrokeStyle(lineWidth: 1, dash: [4, 4]))
                    .foregroundStyle(Night.gold.opacity(0.5))
                    .frame(width: 46, height: 46)
                    .overlay(Image(systemName: "questionmark").font(.system(size: 16)).foregroundStyle(Night.gold.opacity(0.6)))
                    .accessibilityHidden(true)
            }
            EyebrowText(label)
            PairCardView(card: person?.card, playing: pair.isPlaying, faceUp: turned)
                .frame(width: width, height: width / TarotArt.aspect)
            Text(person?.card.name ?? (pair.status == .expired ? "Never drawn" : "Not drawn yet"))
                .font(Theme.display(18))
                .foregroundStyle(person == nil ? Night.cream.opacity(0.55) : Night.gold)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
            if person?.card.reversed == true {
                Text("Reversed").font(.system(size: 12, weight: .semibold)).foregroundStyle(Night.cream.opacity(0.7))
            }
        }
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(person.map { "\(label): \($0.card.name)\($0.card.reversed ? ", reversed" : "")" } ?? "\(label): not drawn yet")
    }

    @ViewBuilder private func detail(_ pair: PairReading, _ psychic: Psychic) -> some View {
        if let notice { PairNotice(text: notice) }
        switch pair.status {
        case .waiting:
            if let invited = pair.invited { waitingFor(invited) } else { invitation(pair) }
            if canAskToNotify {
                Button("Tell me when \(pair.invited ?? "my friend") has drawn") {
                    Task {
                        _ = await app.askToNotify()
                        canAskToNotify = false
                    }
                }
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(Theme.gold)
                .frame(maxWidth: .infinity, minHeight: 50)
                .overlay(Theme.chip.stroke(Theme.gold, lineWidth: 1))
            }
            if let mine = pair.me { meaning(mine, title: "Your card") }
        case .reading:
            HStack(spacing: 10) {
                TypingDots()
                Text("\(psychic.short) is reading the signs…")
                    .font(.system(size: 14).italic())
                    .foregroundStyle(Theme.muted)
            }
            .padding(.horizontal, 14).padding(.vertical, 12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .cardSurface()
            .accessibilityElement(children: .combine)
        case .done:
            readingPanel(pair, psychic)
            if let shareImage {
                ShareLink(item: shareImage, preview: SharePreview("Our As Fate reading for two", image: shareImage)) {
                    Label("Share the reading", systemImage: "square.and.arrow.up")
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(Theme.gold)
                        .frame(maxWidth: .infinity, minHeight: 50)
                        .overlay(Theme.chip.stroke(Theme.gold, lineWidth: 1))
                }
            }
        case .failed, .expired:
            if let mine = pair.me { meaning(mine, title: "Your card") }
            if pair.status == .failed, let theirs = pair.other { meaning(theirs, title: "\(theirs.name)'s card") }
            Button("Start a new reading") { app.replaceTop(with: .pairStart) }
                .buttonStyle(GoldButtonStyle())
        }
    }

    /// Shown instead of the invitation when the reading was addressed to a friend: there is nothing to send.
    private func waitingFor(_ name: String) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            EyebrowText("Waiting for \(name)")
            Text("\(name) will find your invitation under Friends, next time they open the app.")
                .font(.system(size: 16))
                .foregroundStyle(Theme.textSoft)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .cardSurface(strong: true)
    }

    private func invitation(_ pair: PairReading) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            EyebrowText("Invitation code")
            Text(pair.code)
                .font(.system(size: 34, weight: .semibold, design: .monospaced))
                .tracking(6)
                .foregroundStyle(Theme.gold)
                .textSelection(.enabled)
                .accessibilityLabel("Invitation code \(pair.code.map(String.init).joined(separator: " "))")
            if let url = URL(string: pair.link) {
                ShareLink(item: url, message: Text("I drew a card for us in As Fate. Draw yours and we get one reading for the two of us.")) {
                    Text("Send the invitation")
                }
                .buttonStyle(GoldButtonStyle())
            }
            Text("Your friend opens the link, or types the code under “Read with a friend”."
                 + (pair.expires.map { " It stays open until \($0.formatted(.dateTime.weekday(.wide).day().month()))." } ?? ""))
                .font(.system(size: 14))
                .foregroundStyle(Theme.muted)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .cardSurface(strong: true)
    }

    private func meaning(_ person: PairPerson, title: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            EyebrowText(title)
            Text(person.card.name + (person.card.reversed ? ", reversed" : ""))
                .font(Theme.display(20)).foregroundStyle(Theme.textBright)
            Text(person.card.meaning)
                .font(.system(size: 15))
                .foregroundStyle(Theme.textSoft)
                .lineSpacing(2)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .cardSurface()
    }

    private func readingPanel(_ pair: PairReading, _ psychic: Psychic) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 12) {
                AvatarView(psychic: psychic, size: 40)
                VStack(alignment: .leading, spacing: 2) {
                    Text("\(psychic.short)'s reading").font(Theme.display(20)).foregroundStyle(Theme.textBright)
                    Text("The same words for both of you").font(.system(size: 13)).foregroundStyle(Theme.muted)
                }
            }
            ForEach(Array(pair.messages.enumerated()), id: \.offset) { _, part in
                let shape = UnevenRoundedRectangle(topLeadingRadius: 10, bottomLeadingRadius: 2, bottomTrailingRadius: 10, topTrailingRadius: 10)
                Text(part)
                    .font(.system(size: 16))
                    .foregroundStyle(Theme.text)
                    .lineSpacing(2)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 14).padding(.vertical, 11)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Theme.surfaceRaised, in: shape)
                    .overlay(shape.stroke(Theme.border, lineWidth: 1))
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .cardSurface()
    }

    @MainActor private func renderShareImage(_ pair: PairReading, _ psychic: Psychic) {
        guard pair.status == .done, pair.friend != nil else { return }
        let renderer = ImageRenderer(content: PairShareCard(pair: pair, psychic: psychic))
        renderer.scale = 3
        if let image = renderer.uiImage { shareImage = Image(uiImage: image) }
    }
}

/// The image two friends share: both cards with their names, and the opening of the reading.
struct PairShareCard: View {
    let pair: PairReading
    let psychic: Psychic

    var body: some View {
        VStack(spacing: 22) {
            Wordmark(size: 22)
            VStack(spacing: 6) {
                Text("\(pair.inviter.name) & \(pair.friend?.name ?? "")")
                    .font(Theme.display(30, .medium))
                    .foregroundStyle(Theme.textBright)
                    .multilineTextAlignment(.center)
                    .minimumScaleFactor(0.6)
                    .lineLimit(2)
                Text("A READING FOR TWO · \(pair.theme.title.uppercased())")
                    .font(Theme.eyebrow).tracking(1.6).foregroundStyle(Theme.muted)
            }
            HStack(alignment: .top, spacing: 18) {
                ForEach([pair.inviter, pair.friend].compactMap { $0 }, id: \.self) { person in
                    VStack(spacing: 8) {
                        PersonAvatar(name: person.name, avatar: person.avatar, photo: person.photo, size: 40)
                        Text(person.name.uppercased()).font(Theme.eyebrow).tracking(1.2).foregroundStyle(Theme.gold).lineLimit(1)
                        PairCardView(card: person.card, playing: pair.isPlaying)
                            .frame(width: 116, height: 116 / TarotArt.aspect)
                        Text(person.card.name + (person.card.reversed ? ", reversed" : ""))
                            .font(Theme.display(15)).foregroundStyle(Theme.textSoft)
                            .multilineTextAlignment(.center)
                    }
                    .frame(width: 136)
                }
            }
            if let first = pair.messages.first {
                Text("“\(first)”")
                    .font(Theme.display(17))
                    .italic()
                    .foregroundStyle(Theme.text)
                    .multilineTextAlignment(.center)
                    .lineLimit(5)
                    .padding(.horizontal, 10)
            }
            HStack(spacing: 10) {
                AvatarView(psychic: psychic, size: 34)
                Text("Read by \(psychic.name)").font(.system(size: 14, weight: .medium)).foregroundStyle(Theme.textSoft)
            }
        }
        .padding(28)
        .frame(width: 360)
        .background(LinearGradient(colors: [Theme.surfaceRaised, Theme.bg], startPoint: .top, endPoint: .bottom))
        .environment(\.colorScheme, .dark)
    }
}

/// Home-screen entry to readings for two, on a scrap of parchment like the cosmic view's.
struct PairTile: View {
    @EnvironmentObject var app: AppState
    let open: () -> Void

    private var line: String {
        let waiting = app.pairReadings.filter { $0.status == .waiting }.count
        if let invitation = app.friends?.incoming.first { return "\(invitation.inviterName) drew a card and saved one for you" }
        if app.pairReadings.contains(where: { $0.status == .reading }) { return "Both cards are drawn · the reading is coming" }
        if waiting == 1 { return "1 invitation waiting for a friend" }
        if waiting > 1 { return "\(waiting) invitations waiting for friends" }
        return "You each draw a card · one reading for both"
    }

    var body: some View {
        Button(action: open) {
            HStack(spacing: 14) {
                ZStack {
                    miniCard.rotationEffect(.degrees(-10)).offset(x: -9, y: 1)
                    miniCard.rotationEffect(.degrees(9)).offset(x: 9, y: -1)
                }
                .frame(width: 64, height: 64)
                .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 3) {
                    Text("READING FOR TWO")
                        .font(Theme.eyebrow)
                        .tracking(2.2)
                        .foregroundStyle(Paper.accent)
                    Text("Read with a friend")
                        .font(Theme.display(19))
                        .foregroundStyle(Paper.text)
                    Text(line)
                        .font(.system(size: 13))
                        .foregroundStyle(Paper.muted)
                }
                Spacer(minLength: 0)
                Image(systemName: "chevron.right").foregroundStyle(Paper.faint)
            }
            .padding(16)
            .background(Paper.surface)
            .overlay(Rectangle().inset(by: 7).stroke(Paper.border.opacity(0.55), lineWidth: 0.75))
        }
        .buttonStyle(.plain)
    }

    private var miniCard: some View {
        TarotBack().frame(width: 30, height: 30 / TarotArt.aspect)
    }
}

/// A reading for two in the readings list.
struct PairReadingRow: View {
    let pair: PairReading

    private var title: String {
        guard let friend = pair.friend else { return "Waiting for a friend" }
        return "\(pair.inviter.name) & \(friend.name)"
    }
    private var preview: String {
        switch pair.status {
        case .waiting: "Invitation \(pair.code) · not joined yet"
        case .reading: "Both cards are drawn. The reading is on its way."
        case .done: pair.messages.first ?? ""
        case .failed: "The reading didn't come through."
        case .expired: "The invitation ran out."
        }
    }

    var body: some View {
        HStack(spacing: 14) {
            HStack(spacing: -10) {
                PairCardView(card: pair.inviter.card, playing: pair.isPlaying).frame(width: 32, height: 32 / TarotArt.aspect)
                PairCardView(card: pair.friend?.card, playing: pair.isPlaying).frame(width: 32, height: 32 / TarotArt.aspect)
            }
            .frame(width: 54)
            VStack(alignment: .leading, spacing: 4) {
                HStack(alignment: .firstTextBaseline) {
                    Text(title).font(Theme.display(19)).foregroundStyle(Theme.textBright).lineLimit(1)
                    Spacer()
                    Text(pair.theme.title).font(.system(size: 12)).foregroundStyle(Theme.faint).lineLimit(1)
                }
                Text(preview).font(.system(size: 14)).foregroundStyle(Theme.muted).lineLimit(1)
            }
        }
        .padding(14)
        .cardSurface()
    }
}
