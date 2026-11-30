import SwiftUI

struct HomeView: View {
    @EnvironmentObject var app: AppState
    @State private var showSettings = false
    @State private var showMorningPrimer = false
    @State private var showCosmos = false
    /// A question asked from the cosmic view, sent once it has closed.
    @State private var pendingAsk: (question: String, note: String)?

    private var greetLine: String? {
        let name = app.userName.trimmingCharacters(in: .whitespaces)
        switch (name.isEmpty, app.sign) {
        case (false, let sign?): return "Hi \(name) · \(sign)"
        case (false, nil): return "Hi \(name)"
        case (true, let sign?): return "Tonight for \(sign)"
        default: return nil
        }
    }

    // The screen is a collage on a night sky: gold and cream type straight on the sky, today's card
    // on a midnight panel, and the smaller tiles as scraps of torn parchment.

    /// From this width up (an unfolded iPhone Duo held upright) the psychics are shown as a row of
    /// portrait cards instead of a list.
    private static let galleryWidth: CGFloat = 620
    /// From this width up (an unfolded iPhone Duo on its side) the screen is a spread: today's card
    /// on the left page, the psychics and the sky on the right.
    private static let spreadWidth: CGFloat = 760

    var body: some View {
        GeometryReader { geo in
            let gallery = geo.size.width >= Self.galleryWidth
            let spread = geo.size.width >= Self.spreadWidth
            ScrollView {
                VStack(alignment: .leading, spacing: spread ? 22 : 26) {
                    header(night: true)
                    if spread {
                        HStack(alignment: .top, spacing: 30) {
                            VStack(alignment: .leading, spacing: 20) {
                                hero(size: 34, night: true)
                                NightDailyCard(cardWidth: 84, compact: true)
                            }
                            .frame(width: (geo.size.width - 40 - 30) * 0.4)
                            VStack(alignment: .leading, spacing: 18) {
                                psychicGallery
                                PairTile { app.path.append(.pairStart) }.paperScrap(seed: 53, tilt: 0.5)
                                CosmosTile { showCosmos = true }.paperScrap(seed: 11, tilt: -0.5)
                                HStack(alignment: .top, spacing: 14) {
                                    if !app.morningMessagesOn && !app.morningPromptDismissed {
                                        morningPrompt.paperScrap(seed: 23, tilt: 0.7)
                                    }
                                    modeBanner.paperScrap(seed: 37, tilt: -0.6)
                                }
                            }
                        }
                    } else if gallery {
                        hero(size: 40, night: true)
                        psychicGallery
                        NightDailyCard()
                        PairTile { app.path.append(.pairStart) }.paperScrap(seed: 53, tilt: 0.4)
                        CosmosTile { showCosmos = true }.paperScrap(seed: 11, tilt: -0.4)
                        if !app.morningMessagesOn && !app.morningPromptDismissed {
                            morningPrompt.paperScrap(seed: 23, tilt: 0.5)
                        }
                        modeBanner.paperScrap(seed: 37, tilt: -0.4)
                    } else {
                        hero(size: 40, night: true)
                        tiles
                        psychics
                    }

                    Text("For entertainment only.")
                        .font(.system(size: 12))
                        .foregroundStyle(Night.cream.opacity(0.55))
                        .multilineTextAlignment(.center)
                        .frame(maxWidth: .infinity)
                }
                .padding(.horizontal, 20)
                .padding(.bottom, 24)
            }
            .background(NightSky().ignoresSafeArea())
        }
        .toolbar(.hidden, for: .navigationBar)
        .sheet(isPresented: $showSettings) { SettingsView() }
        // A tapped morning message opens the chat, so close anything covering it.
        .onReceive(NotificationCenter.default.publisher(for: .openDailyCard)) { _ in
            showSettings = false
            showMorningPrimer = false
        }
        // The same for a tapped notification about a reading for two.
        .onReceive(NotificationCenter.default.publisher(for: .openPairFromPush)) { _ in
            showSettings = false
            showMorningPrimer = false
            showCosmos = false
        }
        .fullScreenCover(isPresented: $showCosmos, onDismiss: {
            if let ask = pendingAsk {
                pendingAsk = nil
                app.openChat(app.matchedPsychic, asking: ask.question, note: ask.note)
            }
        }) {
            CosmosView(onAsk: { pendingAsk = ($0, $1) })
        }
        .sheet(isPresented: $showMorningPrimer) {
            MorningMessagesPrimer()
                .presentationDetents([.large])
        }
        .task { await app.checkServer() }
    }

    private func hero(size: CGFloat, night: Bool) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            if let greetLine {
                Text(greetLine)
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(night ? Night.gold : Theme.gold)
            }
            Text("Ask anything.\nThe cards are listening.")
                .font(Theme.display(size, .medium))
                .foregroundStyle(night ? Night.cream : Theme.textBright)
                .fixedSize(horizontal: false, vertical: true)
            Text("Pick a psychic for a playful reading on love, work, or whatever is on your mind tonight.")
                .font(.system(size: 16))
                .foregroundStyle(night ? Night.cream.opacity(0.72) : Theme.muted)
                .lineSpacing(3)
                .fixedSize(horizontal: false, vertical: true)
            if night { MoonPhases().padding(.top, 8) } else { Flourish().padding(.top, 6) }
        }
    }

    /// Today's card, the sky, and the smaller prompts under them.
    private var tiles: some View {
        VStack(alignment: .leading, spacing: 22) {
            NightDailyCard(cardWidth: 92)
            PairTile { app.path.append(.pairStart) }.paperScrap(seed: 53, tilt: 0.5)
            CosmosTile { showCosmos = true }.paperScrap(seed: 11, tilt: -0.5)
            if !app.morningMessagesOn && !app.morningPromptDismissed {
                morningPrompt.paperScrap(seed: 23, tilt: 0.6)
            }
            modeBanner.paperScrap(seed: 37, tilt: -0.4)
        }
    }

    /// The psychics side by side as portrait cards, for wide screens.
    private var psychicGallery: some View {
        VStack(alignment: .leading, spacing: 12) {
            psychicsHeading
            HStack(alignment: .top, spacing: 10) {
                ForEach(Catalog.psychics) { p in
                    NavigationLink(value: Route.profile(p.id)) {
                        PsychicPortraitCard(psychic: p)
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }

    /// Shown over the night sky, so in its colours.
    private var psychicsHeading: some View {
        HStack {
            Text("PSYCHICS ONLINE")
                .font(Theme.eyebrow)
                .tracking(2.2)
                .foregroundStyle(Night.gold)
            Spacer()
            HStack(spacing: 6) {
                Circle().fill(Night.online).frame(width: 7, height: 7)
                Text("\(Catalog.psychics.count) available")
            }
            .font(.system(size: 13))
            .foregroundStyle(Night.online)
        }
    }

    private var psychics: some View {
        VStack(alignment: .leading, spacing: 12) {
            psychicsHeading
            ForEach(Catalog.psychics) { p in
                NavigationLink(value: Route.profile(p.id)) {
                    PsychicRow(psychic: p)
                }
                .buttonStyle(.plain)
            }
        }
    }

    private func header(night: Bool) -> some View {
        let ink = night ? Night.cream : Theme.text
        let ring = night ? Night.gold.opacity(0.7) : Theme.borderStrong
        return HStack {
            Wordmark(color: night ? Night.gold : Theme.gold)
            Spacer()
            Button { app.path.append(.readings) } label: {
                Image(systemName: "book.closed")
                    .font(.system(size: 18))
                    .frame(width: 44, height: 44)
                    .overlay(Circle().stroke(ring, lineWidth: 1))
                    .overlay(alignment: .topTrailing) {
                        if app.readings.count + app.pairReadings.count > 0 {
                            Text("\(app.readings.count + app.pairReadings.count)")
                                .font(.system(size: 11, weight: .bold))
                                .foregroundStyle(Theme.onGold)
                                .frame(minWidth: 18, minHeight: 18)
                                .background(Theme.gold, in: Theme.chip)
                                .offset(x: 3, y: -3)
                        }
                    }
            }
            .foregroundStyle(ink)
            .accessibilityLabel("Your readings")

            Button { showSettings = true } label: {
                Image(systemName: "gearshape")
                    .font(.system(size: 18))
                    .frame(width: 44, height: 44)
                    .overlay(Circle().stroke(ring, lineWidth: 1))
            }
            .foregroundStyle(ink)
            .accessibilityLabel("Settings")
        }
        .padding(.top, 8)
    }

    private var morningPrompt: some View {
        let p = app.matchedPsychic
        return Button { showMorningPrimer = true } label: {
            HStack(spacing: 12) {
                AvatarView(psychic: p, size: 40)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Get a morning message from \(p.short)")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(Paper.text)
                    Text("Your card of the day, every morning at \(MorningMessages.hour):00")
                        .font(.system(size: 13))
                        .foregroundStyle(Paper.muted)
                }
                Spacer(minLength: 0)
                Image(systemName: "bell.badge").foregroundStyle(Paper.accent)
            }
            .padding(14)
            .background(Paper.surface)
        }
        .buttonStyle(.plain)
    }

    private var banner: (icon: String, color: Color, text: String) {
        if !app.isLive { return ("wand.and.stars", Paper.accent, "Demo mode · connect a reading server in Settings") }
        if app.serverOnline == false { return ("wifi.exclamationmark", Paper.accent, "Can't reach the reading server · tap to check") }
        return ("sparkles", Paper.green, "Live readings are on")
    }

    @ViewBuilder private var modeBanner: some View {
        Button { showSettings = true } label: {
            HStack(spacing: 10) {
                Image(systemName: banner.icon)
                    .foregroundStyle(banner.color)
                Text(banner.text)
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(Paper.text)
                    .multilineTextAlignment(.leading)
                Spacer(minLength: 0)
                Image(systemName: "chevron.right").font(.system(size: 12)).foregroundStyle(Paper.faint)
            }
            .padding(.horizontal, 14).padding(.vertical, 12)
            .background(Paper.surface)
        }
        .buttonStyle(.plain)
    }
}

/// A psychic as a tall portrait card, framed like the tarot cards: photo, name and speciality,
/// with today's mood underneath.
struct PsychicPortraitCard: View {
    let psychic: Psychic
    @ObservedObject private var photos = PsychicPhotos.shared

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: Theme.radius, style: .continuous)
        let cream = Color(hex: 0xFBF1DC)
        VStack(alignment: .leading, spacing: 7) {
            Theme.surfaceRaised
                .aspectRatio(TarotArt.aspect, contentMode: .fit)
                .overlay {
                    if let image = photos.image(for: psychic) {
                        Image(uiImage: image).resizable().scaledToFill()
                    }
                }
                .overlay(LinearGradient(colors: [.clear, .black.opacity(0.82)], startPoint: .center, endPoint: .bottom))
                .overlay(alignment: .bottomLeading) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(psychic.short)
                            .font(Theme.display(17))
                            .foregroundStyle(cream)
                            .lineLimit(1)
                            .minimumScaleFactor(0.7)
                        Text(psychic.specialty)
                            .font(.system(size: 10.5, weight: .medium))
                            .foregroundStyle(cream.opacity(0.86))
                            .lineLimit(2)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .padding(8)
                }
                .clipShape(shape)
                .overlay(shape.stroke(Night.gold.opacity(0.9), lineWidth: 1))
                .overlay(shape.inset(by: 3.5).stroke(cream.opacity(0.4), lineWidth: 0.75))
                .shadow(color: .black.opacity(0.45), radius: 6, y: 3)
            Text(Daily.mood(for: psychic.id))
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(Night.cream.opacity(0.75))
                .lineLimit(2)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(psychic.name), \(psychic.specialty). Mood today: \(Daily.mood(for: psychic.id))")
    }
}

struct PsychicRow: View {
    let psychic: Psychic

    var body: some View {
        HStack(spacing: 14) {
            AvatarView(psychic: psychic, size: 62)
            VStack(alignment: .leading, spacing: 3) {
                Text(psychic.name).font(Theme.display(21)).foregroundStyle(Theme.textBright)
                Text(psychic.specialty).font(.system(size: 13, weight: .medium)).foregroundStyle(Theme.gold)
                Text(psychic.tagline).font(.system(size: 13)).foregroundStyle(Theme.muted)
                HStack(spacing: 5) {
                    Image(systemName: "sparkle").font(.system(size: 10))
                    Text(Daily.mood(for: psychic.id))
                }
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(Theme.lilac)
                .padding(.top, 2)
                .accessibilityLabel("Mood today: \(Daily.mood(for: psychic.id))")
            }
            Spacer(minLength: 0)
            Image(systemName: "chevron.right").foregroundStyle(Theme.faint)
        }
        .padding(14)
        .cardSurface()
        .contentShape(Rectangle())
    }
}

/// Home-screen entry to the cosmic view, with a one-line teaser about today's sky.
struct CosmosTile: View {
    let open: () -> Void
    @State private var twinkle = false

    private var teaser: String {
        let today = Ephemeris.placements(on: Date())
        let retro = today.filter(\.retrograde).map(\.body.name)
        let moon = today.first { $0.body == .moon }?.sign.name ?? ""
        // Lead with the planets people talk about: Mercury, then Venus, then Mars.
        let personal = retro.filter { ["Mercury", "Venus", "Mars"].contains($0) }
        switch (personal.count, retro.count) {
        case (_, 0): return "No planets retrograde · Moon in \(moon)"
        case (0, _): return "Moon in \(moon) · \(retro.count) slow planets retrograde"
        case (1, 1): return "\(personal[0]) is retrograde · Moon in \(moon)"
        case (1, _): return "\(personal[0]) is retrograde, plus \(retro.count - 1) more"
        default: return "\(personal[0]) and \(personal[1]) are retrograde"
        }
    }

    var body: some View {
        Button(action: open) {
            HStack(spacing: 14) {
                ZStack {
                    Circle().fill(RadialGradient(colors: [Color(hex: 0xFFD27A), Color(hex: 0xE89A4A).opacity(0)],
                                                 center: .center, startRadius: 2, endRadius: 22))
                        .frame(width: 44, height: 44)
                        .scaleEffect(twinkle ? 1.12 : 0.95)
                    ForEach(0..<3) { i in
                        Circle()
                            .stroke(Paper.border.opacity(0.45), lineWidth: 1)
                            .frame(width: CGFloat(30 + i * 16), height: CGFloat(30 + i * 16))
                    }
                    Circle().fill(Color(hex: 0x5FA8E8)).frame(width: 6, height: 6)
                        .offset(x: 23).rotationEffect(.degrees(twinkle ? 40 : -20))
                    Circle().fill(Color(hex: 0xE0704A)).frame(width: 5, height: 5)
                        .offset(x: -31).rotationEffect(.degrees(twinkle ? -25 : 10))
                }
                .frame(width: 64, height: 64)
                VStack(alignment: .leading, spacing: 3) {
                    Text("COSMIC VIEW")
                        .font(Theme.eyebrow)
                        .tracking(2.2)
                        .foregroundStyle(Paper.accent)
                    Text("See where the planets are")
                        .font(Theme.display(19))
                        .foregroundStyle(Paper.text)
                    Text(teaser)
                        .font(.system(size: 13))
                        .foregroundStyle(Paper.muted)
                }
                Spacer(minLength: 0)
                Image(systemName: "chevron.right").foregroundStyle(Paper.faint)
            }
            .padding(16)
            .background(Paper.surface)
            // A ruled line inside the torn edge, like a printed border.
            .overlay(Rectangle().inset(by: 7).stroke(Paper.border.opacity(0.55), lineWidth: 0.75))
        }
        .buttonStyle(.plain)
        .onAppear {
            withAnimation(.easeInOut(duration: 3).repeatForever(autoreverses: true)) { twinkle = true }
        }
    }
}
