import SwiftUI
import UIKit

struct AvatarView: View {
    let psychic: Psychic
    var size: CGFloat = 56
    /// Photos changed in Psychic Studio replace the built-in ones once downloaded.
    @ObservedObject private var photos = PsychicPhotos.shared

    var body: some View {
        Group {
            if let image = photos.image(for: psychic) {
                Image(uiImage: image).resizable().scaledToFill()
            } else {
                // No photo yet (a psychic added in Psychic Studio): their initial.
                Theme.surfaceRaised.overlay(
                    Text(String(psychic.short.prefix(1)).uppercased())
                        .font(Theme.display(size * 0.42))
                        .foregroundStyle(Color(hex: psychic.ringHex)))
            }
        }
        .frame(width: size, height: size)
        .clipShape(Circle())
        .overlay(Circle().stroke(Color(hex: psychic.ringHex), lineWidth: size > 80 ? 2 : 1.5))
        .accessibilityHidden(true)
    }
}

struct Wordmark: View {
    var size: CGFloat = 28
    var color: Color = Theme.gold
    var body: some View {
        // The name is long: it shrinks to fit beside the header buttons.
        Text("As Fate Would Have It")
            .font(Theme.display(size))
            .lineLimit(1)
            .minimumScaleFactor(0.5)
            .foregroundStyle(color)
    }
}

/// A small face-up card.
struct MiniTarotCard: View {
    let card: TarotCard
    var width: CGFloat = 48

    var body: some View {
        TarotArt(card: card, compact: true)
            .frame(width: width, height: width / TarotArt.aspect)
    }
}

struct TypingDots: View {
    var body: some View {
        TimelineView(.periodic(from: .now, by: 0.35)) { context in
            let step = Int(context.date.timeIntervalSinceReferenceDate / 0.35) % 3
            HStack(spacing: 5) {
                ForEach(0..<3, id: \.self) { i in
                    Circle()
                        .fill(Theme.lilac)
                        .frame(width: 7, height: 7)
                        .opacity(i == step ? 1 : 0.3)
                }
            }
        }
    }
}

struct Pill: View {
    let text: String
    var body: some View {
        Text(text)
            .font(.system(size: 13))
            .foregroundStyle(Theme.textSoft)
            .padding(.horizontal, 14).padding(.vertical, 7)
            .background(Theme.surfaceRaised, in: Theme.chip)
            .overlay(Theme.chip.stroke(Theme.border, lineWidth: 1))
    }
}

/// The avatars people can pick from. Each is a symbol on a coloured disc; the id is what is saved and
/// sent to the server, so the other person in a reading sees the same one.
struct AvatarChoice: Identifiable, Hashable {
    let id: String
    /// What VoiceOver calls it.
    let name: String
    /// SF Symbol name.
    let symbol: String
    let tintHex: UInt32

    static let all: [AvatarChoice] = [
        .init(id: "sun", name: "Sun", symbol: "sun.max.fill", tintHex: 0x9A6A24),
        .init(id: "moon", name: "Moon", symbol: "moon.stars.fill", tintHex: 0x2F5F7C),
        .init(id: "star", name: "Stars", symbol: "sparkles", tintHex: 0x6A58B4),
        .init(id: "eye", name: "Eye", symbol: "eye.fill", tintHex: 0x7A4E8C),
        .init(id: "flame", name: "Flame", symbol: "flame.fill", tintHex: 0x9A3B4A),
        .init(id: "leaf", name: "Leaf", symbol: "leaf.fill", tintHex: 0x4A7A5E),
        .init(id: "cat", name: "Cat", symbol: "cat.fill", tintHex: 0x3D3F6E),
        .init(id: "bird", name: "Bird", symbol: "bird.fill", tintHex: 0x3F6F6A),
        .init(id: "crown", name: "Crown", symbol: "crown.fill", tintHex: 0x8A5A2B),
        .init(id: "heart", name: "Heart", symbol: "heart.fill", tintHex: 0xA0465A),
        .init(id: "bolt", name: "Lightning", symbol: "bolt.fill", tintHex: 0x4B5FA8),
        .init(id: "drop", name: "Water", symbol: "drop.fill", tintHex: 0x2D6A8A),
    ]

    static func find(_ id: String?) -> AvatarChoice? { all.first { $0.id == id } }
}

/// A person's avatar: the one they picked, or else their initial on a disc whose colour comes from
/// their name. Either way it looks the same wherever they appear.
struct PersonAvatar: View {
    let name: String
    /// The id of the avatar they picked (see `AvatarChoice`). Nil or unknown: their initial.
    var avatar: String? = nil
    var size: CGFloat = 44

    private static let tints: [UInt32] = [0x6A58B4, 0x8C6634, 0x4A7A5E, 0x2F5F7C, 0x9A3B4A, 0x7A4E8C, 0x3F6F6A]

    private var choice: AvatarChoice? { AvatarChoice.find(avatar) }
    private var initial: String {
        name.trimmingCharacters(in: .whitespacesAndNewlines).first.map { String($0).uppercased() } ?? "?"
    }
    private var tint: Color {
        if let choice { return Color(hex: choice.tintHex) }
        let key = name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return Color(hex: Self.tints[Int(Daily.stableHash(key) % UInt64(Self.tints.count))])
    }

    var body: some View {
        Group {
            if let choice {
                Image(systemName: choice.symbol).font(.system(size: size * 0.44))
            } else {
                Text(initial).font(Theme.display(size * 0.46, .medium))
            }
        }
        .foregroundStyle(Night.cream)
        .frame(width: size, height: size)
        .background(
            LinearGradient(colors: [tint, tint.opacity(0.55)], startPoint: .topLeading, endPoint: .bottomTrailing),
            in: Circle()
        )
        .overlay(Circle().stroke(Night.gold.opacity(0.85), lineWidth: max(1, size * 0.035)))
        .overlay(Circle().inset(by: size * 0.07).stroke(Night.gold.opacity(0.3), lineWidth: 0.75))
        .accessibilityHidden(true)
    }
}

/// All the avatars to pick from, in a grid: your initial first, then the built-in ones. Everything is
/// visible at once, so nothing has to be discovered by scrolling.
struct AvatarPicker: View {
    @Binding var selection: String?
    /// Whose initial the first option shows.
    let name: String
    var size: CGFloat = 50

    var body: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: size + 8, maximum: size + 24), spacing: 10)], spacing: 12) {
            option(nil, label: "Your initial")
            ForEach(AvatarChoice.all) { choice in option(choice.id, label: choice.name) }
        }
    }

    private func option(_ id: String?, label: String) -> some View {
        let selected = selection == id
        return Button { selection = id } label: {
            PersonAvatar(name: name.isEmpty ? "?" : name, avatar: id, size: size)
                .overlay(alignment: .bottomTrailing) {
                    if selected {
                        Image(systemName: "checkmark.circle.fill")
                            .font(.system(size: size * 0.4))
                            .foregroundStyle(Theme.onGold, Theme.gold)
                            .background(Circle().fill(Night.panel).padding(1))
                            .offset(x: 3, y: 3)
                    }
                }
                .scaleEffect(selected ? 1.06 : 1)
                .animation(.spring(response: 0.3, dampingFraction: 0.7), value: selected)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .sensoryFeedback(.selection, trigger: selected)
    }
}
