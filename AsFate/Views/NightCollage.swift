import SwiftUI

/// The wide home screen's look: a navy night sky with gold, and parchment panels laid over it like
/// torn scraps of paper in a collage.
enum Night {
    static let skyTop = Color(hex: 0x14204A)
    static let skyBottom = Color(hex: 0x0A1028)
    static let panel = Color(hex: 0x0B1330)
    static let gold = Color(hex: 0xE2B659)
    static let cream = Color(hex: 0xF4E9D2)
    static let online = Color(hex: 0x9BD3A8)
}

/// Ink-on-parchment colours for the panels that are shown as scraps of paper.
enum Paper {
    static let surface = Color(hex: 0xF6ECD6)
    static let text = Color(hex: 0x1E140C)
    static let muted = Color(hex: 0x6E5C4A)
    static let faint = Color(hex: 0x8A7864)
    /// Vermilion, like a manuscript's rubrics.
    static let accent = Color(hex: 0xAE3A24)
    static let green = Color(hex: 0x4E7A4A)
    static let border = Color(hex: 0x8A6F4A)
}

/// Repeatable pseudo-random numbers, so the stars and torn edges look the same on every redraw.
private struct Scatter {
    private var state: UInt64
    init(seed: UInt64) { state = seed &* 6364136223846793005 &+ 1442695040888963407 }
    /// The next value, from 0 up to 1.
    mutating func next() -> CGFloat {
        state = state &* 6364136223846793005 &+ 1442695040888963407
        return CGFloat((state >> 33) % 10_000) / 10_000
    }
}

/// The background: a navy gradient scattered with small stars and a few gold four-pointed ones.
/// When another phone is close (see `Nearby`), the stars drift toward the edge facing it.
struct NightSky: View {
    @ObservedObject private var nearby = Nearby.shared

    var body: some View {
        let pull = nearby.pull
        Canvas { context, size in
            let strength = pull?.strength ?? 0
            let toward = pull?.direction ?? .zero
            // Each star moves by its own amount, nearer ones further, so the sky seems to lean rather than slide.
            func drifted(_ p: CGPoint, depth: CGFloat) -> CGPoint {
                let reach = 26 + 90 * depth
                return CGPoint(x: p.x + toward.dx * strength * reach, y: p.y + toward.dy * strength * reach)
            }
            var scatter = Scatter(seed: 7)
            for _ in 0..<Int(size.width * size.height / 4800) {
                let x = scatter.next() * size.width, y = scatter.next() * size.height
                let r = 0.4 + scatter.next() * 1.1
                let gold = scatter.next() > 0.7
                let opacity = 0.25 + scatter.next() * 0.55
                let at = drifted(CGPoint(x: x, y: y), depth: (r - 0.4) / 1.1)
                // The gold ones warm up as the phones close in.
                let glow = gold ? strength * 0.35 : 0
                context.fill(Path(ellipseIn: CGRect(x: at.x - r, y: at.y - r, width: r * 2, height: r * 2)),
                             with: .color((gold ? Night.gold : Night.cream).opacity(min(1, opacity + glow))))
            }
            for _ in 0..<Int(size.width / 170) {
                let center = CGPoint(x: scatter.next() * size.width, y: scatter.next() * size.height)
                let r = 5 + scatter.next() * 6
                context.fill(Self.star(at: drifted(center, depth: 1), radius: r * (1 + strength * 0.5)),
                             with: .color(Night.gold.opacity(0.75 + strength * 0.25)))
            }
        }
        .animation(.easeOut(duration: 0.25), value: pull)
        .background(LinearGradient(colors: [Night.skyTop, Night.skyBottom], startPoint: .top, endPoint: .bottom))
        .accessibilityHidden(true)
    }

    /// A four-pointed star with thin, concave arms.
    static func star(at c: CGPoint, radius r: CGFloat) -> Path {
        var path = Path()
        let waist = r * 0.16
        for i in 0..<4 {
            let a = CGFloat(i) * .pi / 2, b = a + .pi / 4
            let tip = CGPoint(x: c.x + cos(a) * r, y: c.y + sin(a) * r)
            let dip = CGPoint(x: c.x + cos(b) * waist, y: c.y + sin(b) * waist)
            if i == 0 { path.move(to: tip) } else { path.addLine(to: tip) }
            path.addLine(to: dip)
        }
        path.closeSubpath()
        return path
    }
}

/// A rectangle with ragged edges, like paper torn by hand.
struct TornEdge: Shape {
    var seed: UInt64 = 1
    /// How deep the tears go, in points.
    var depth: CGFloat = 3

    func path(in rect: CGRect) -> Path {
        var scatter = Scatter(seed: seed)
        var points: [CGPoint] = []
        let step: CGFloat = 7
        func bite() -> CGFloat { scatter.next() * depth }
        var x = rect.minX
        while x < rect.maxX { points.append(CGPoint(x: x, y: rect.minY + bite())); x += step * (0.6 + scatter.next()) }
        var y = rect.minY
        while y < rect.maxY { points.append(CGPoint(x: rect.maxX - bite(), y: y)); y += step * (0.6 + scatter.next()) }
        x = rect.maxX
        while x > rect.minX { points.append(CGPoint(x: x, y: rect.maxY - bite())); x -= step * (0.6 + scatter.next()) }
        y = rect.maxY
        while y > rect.minY { points.append(CGPoint(x: rect.minX + bite(), y: y)); y -= step * (0.6 + scatter.next()) }
        var path = Path()
        path.addLines(points)
        path.closeSubpath()
        return path
    }
}

extension View {
    /// Tears the view's edges, tilts it a touch and drops a shadow, so a panel reads as a scrap of
    /// paper lying on the page.
    func paperScrap(seed: UInt64, tilt: Double = 0) -> some View {
        mask(TornEdge(seed: seed))
            .shadow(color: .black.opacity(0.45), radius: 7, x: 0, y: 4)
            .rotationEffect(.degrees(tilt))
    }
}

/// A row of moon phases, waxing to full and waning again, used as a divider.
struct MoonPhases: View {
    var size: CGFloat = 16

    var body: some View {
        HStack(spacing: size * 0.55) {
            ForEach(0..<5, id: \.self) { i in
                // How far the shadow has slid off the disc: 0 at the ends, all the way at full moon.
                let lit = [0.35, 0.7, 1, 0.7, 0.35][i]
                let side: CGFloat = i < 2 ? -1 : 1
                Circle()
                    .fill(Night.cream)
                    .overlay(
                        Circle()
                            .fill(Night.skyTop)
                            .offset(x: side * size * lit)
                            .opacity(i == 2 ? 0 : 1)
                    )
                    .clipShape(Circle())
                    .overlay(Circle().stroke(Night.gold.opacity(0.7), lineWidth: 0.75))
                    .frame(width: i == 2 ? size * 1.25 : size, height: i == 2 ? size * 1.25 : size)
            }
        }
        .accessibilityHidden(true)
    }
}

/// Thin gold rays, alternately long and short, for behind the card of the day.
private struct GoldRays: Shape {
    func path(in rect: CGRect) -> Path {
        var path = Path()
        let c = CGPoint(x: rect.midX, y: rect.midY), outer = min(rect.width, rect.height) / 2
        for i in 0..<32 {
            let a = CGFloat(i) / 32 * 2 * .pi
            let end = outer * (i.isMultiple(of: 2) ? 1 : 0.78)
            path.move(to: CGPoint(x: c.x + cos(a) * outer * 0.2, y: c.y + sin(a) * outer * 0.2))
            path.addLine(to: CGPoint(x: c.x + cos(a) * end, y: c.y + sin(a) * end))
        }
        return path
    }
}

/// Home screen tile: today's card on a midnight panel with a gold sunburst behind it, read by your
/// psychic, with a streak.
struct NightDailyCard: View {
    @EnvironmentObject var app: AppState
    var cardWidth: CGFloat = 112
    /// Tighter spacing and a smaller title, for the narrow left page of the unfolded Duo on its side,
    /// where the turned card and its message have to fit beside the hero without scrolling.
    var compact = false

    var body: some View {
        let p = app.matchedPsychic
        let card = app.todaysCard
        let revealed = app.revealedToday
        let shape = RoundedRectangle(cornerRadius: Theme.radius, style: .continuous)

        VStack(alignment: .leading, spacing: compact ? 14 : 22) {
            HStack {
                Text("CARD OF THE DAY")
                    .font(Theme.eyebrow)
                    .tracking(2.2)
                    .foregroundStyle(Night.gold)
                Spacer()
                if app.dailyStreak > 0 {
                    Label("\(app.dailyStreak) day\(app.dailyStreak == 1 ? "" : "s")", systemImage: "flame.fill")
                        .labelStyle(.titleAndIcon)
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(Night.gold)
                        .padding(.horizontal, 10).padding(.vertical, 4)
                        .background(Night.gold.opacity(0.16), in: Theme.chip)
                        .accessibilityLabel("\(app.dailyStreak) day streak")
                }
            }

            Button {
                withAnimation(.spring(response: 0.55, dampingFraction: 0.8)) { app.revealDailyCard() }
            } label: {
                HStack(alignment: .top, spacing: compact ? 18 : 30) {
                    TarotTile(card: card, revealed: revealed, compact: true)
                        .frame(width: cardWidth)
                        .background(
                            // Fading out with distance, so the rays don't run through the text beside the card.
                            GoldRays()
                                .stroke(RadialGradient(colors: [Night.gold.opacity(0.75), Night.gold.opacity(0.45), .clear],
                                                       center: .center, startRadius: cardWidth * 0.5, endRadius: cardWidth * 1.2),
                                        lineWidth: 1)
                                .frame(width: cardWidth * 2.4, height: cardWidth * 2.4)
                        )
                        .shadow(color: .black.opacity(0.5), radius: 8, y: 4)
                    VStack(alignment: .leading, spacing: 8) {
                        if revealed {
                            Text(card.name).font(Theme.display(compact ? 20 : 24)).foregroundStyle(Night.gold)
                            Text(Daily.morningMessage(psychicID: p.id, name: firstName, card: card))
                                .font(.system(size: 14))
                                .foregroundStyle(Night.cream.opacity(0.85))
                                .fixedSize(horizontal: false, vertical: true)
                        } else {
                            Text("Tap to turn your card").font(Theme.display(compact ? 20 : 24)).foregroundStyle(Night.cream)
                            Text("\(p.short) will read it for you.")
                                .font(.system(size: 14))
                                .foregroundStyle(Night.cream.opacity(0.7))
                        }
                    }
                    Spacer(minLength: 0)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            // Not `.disabled`, which would dim the revealed reading; tapping again does nothing.
            .allowsHitTesting(!revealed)
            .accessibilityHint(revealed ? "" : "Reveals today's card")

            if revealed {
                Button { app.askAboutDailyCard() } label: {
                    Label("Ask \(p.short) about it", systemImage: "bubble.left.and.text.bubble.right")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(Night.panel)
                        .frame(maxWidth: .infinity, minHeight: 44)
                        .background(Night.gold, in: Theme.chip)
                }
                .transition(.opacity.combined(with: .move(edge: .top)))
            }
        }
        .padding(18)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Night.panel, in: shape)
        .clipShape(shape)
        .overlay(shape.stroke(Night.gold.opacity(0.8), lineWidth: 1))
        .overlay(shape.inset(by: 4).stroke(Night.gold.opacity(0.3), lineWidth: 0.75))
    }

    private var firstName: String { app.userName.trimmingCharacters(in: .whitespaces) }
}

/// The moment two phones touch: a line of gold stars runs from the middle of the screen to the edge
/// facing the other phone, where the other screen's line meets it, like one constellation across both.
/// Shown over everything, with no words.
struct NearbyConstellation: View {
    @ObservedObject private var nearby = Nearby.shared
    @State private var progress: CGFloat = 0

    var body: some View {
        if let toward = nearby.joining {
            Canvas { context, size in
                let middle = CGPoint(x: size.width / 2, y: size.height / 2)
                // Far enough to run off the edge whichever way it points.
                let length = max(size.width, size.height) * 0.62
                var scatter = Scatter(seed: 31)
                let count = 7
                var points: [CGPoint] = []
                for i in 0..<count {
                    let along = CGFloat(i) / CGFloat(count - 1)
                    // A slight zigzag across the line, so it reads as a constellation and not a ruler.
                    let across = (scatter.next() - 0.5) * 46 * (i == 0 || i == count - 1 ? 0.2 : 1)
                    points.append(CGPoint(x: middle.x + toward.dx * length * along - toward.dy * across,
                                          y: middle.y + toward.dy * length * along + toward.dx * across))
                }
                let lit = progress * CGFloat(count)
                var line = Path()
                for (i, point) in points.enumerated() where CGFloat(i) < lit {
                    if i == 0 { line.move(to: point) } else { line.addLine(to: point) }
                }
                context.stroke(line, with: .color(Night.gold.opacity(0.6)), lineWidth: 1)
                for (i, point) in points.enumerated() where CGFloat(i) < lit {
                    let fresh = min(1, lit - CGFloat(i))
                    context.fill(NightSky.star(at: point, radius: 7 + 7 * fresh), with: .color(Night.gold.opacity(Double(fresh))))
                }
            }
            .background(Night.skyBottom.opacity(0.55 * min(1, progress * 2)))
            .ignoresSafeArea()
            .allowsHitTesting(false)
            .accessibilityHidden(true)
            .transition(.opacity)
            .onAppear {
                progress = 0
                withAnimation(.easeOut(duration: 1.3)) { progress = 1 }
            }
        }
    }
}
