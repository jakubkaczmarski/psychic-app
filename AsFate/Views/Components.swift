import PhotosUI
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

/// The avatars people can pick from: round details from the tarot deck the app already uses, so they
/// belong with everything else on screen. The id is what is saved and sent to the server, so the other
/// person in a reading sees the same one.
struct AvatarChoice: Identifiable, Hashable {
    let id: String
    /// What VoiceOver calls it.
    let name: String
    /// The card image in the asset catalog.
    let asset: String
    /// The point of the card (0...1 across and down) that sits in the middle of the circle.
    let focusX: CGFloat
    let focusY: CGFloat
    /// How far in the circle is zoomed: 1 shows the card's full width.
    let zoom: CGFloat

    static let all: [AvatarChoice] = [
        .init(id: "sun", name: "The Sun", asset: "tarot_sun", focusX: 0.5, focusY: 0.2, zoom: 1.55),
        .init(id: "moon", name: "The Moon", asset: "tarot_moon", focusX: 0.5, focusY: 0.18, zoom: 1.9),
        .init(id: "star", name: "The Star", asset: "tarot_star", focusX: 0.5, focusY: 0.2, zoom: 1.8),
        .init(id: "fool", name: "The Fool", asset: "tarot_fool", focusX: 0.52, focusY: 0.27, zoom: 1.7),
        .init(id: "magician", name: "The Magician", asset: "tarot_magician", focusX: 0.5, focusY: 0.3, zoom: 1.7),
        .init(id: "priestess", name: "The High Priestess", asset: "tarot_high_priestess", focusX: 0.5, focusY: 0.28, zoom: 1.8),
        .init(id: "empress", name: "The Empress", asset: "tarot_empress", focusX: 0.5, focusY: 0.3, zoom: 1.8),
        .init(id: "lovers", name: "The Lovers", asset: "tarot_lovers", focusX: 0.5, focusY: 0.22, zoom: 1.6),
        .init(id: "strength", name: "Strength", asset: "tarot_strength", focusX: 0.46, focusY: 0.36, zoom: 1.35),
        .init(id: "hermit", name: "The Hermit", asset: "tarot_hermit", focusX: 0.47, focusY: 0.24, zoom: 1.8),
        .init(id: "wheel", name: "Wheel of Fortune", asset: "tarot_wheel_of_fortune", focusX: 0.5, focusY: 0.47, zoom: 1.35),
        .init(id: "temperance", name: "Temperance", asset: "tarot_temperance", focusX: 0.5, focusY: 0.25, zoom: 1.8),
    ]

    static func find(_ id: String?) -> AvatarChoice? { all.first { $0.id == id } }
}

/// A person's avatar in a gold ring: the tarot detail they picked, their own photo, or else their
/// initial in gold on midnight blue. Either way it looks the same wherever they appear.
struct PersonAvatar: View {
    let name: String
    /// The id of the avatar they picked (see `AvatarChoice`), or "photo". Nil or unknown: their initial.
    var avatar: String? = nil
    /// Where the server keeps their uploaded photo, when "photo" is their avatar.
    var photo: String? = nil
    /// A photo already in hand (your own), shown without asking the server.
    var image: UIImage? = nil
    var size: CGFloat = 44
    @ObservedObject private var photos = AvatarPhotos.shared

    private var choice: AvatarChoice? { AvatarChoice.find(avatar) }
    private var initial: String {
        name.trimmingCharacters(in: .whitespacesAndNewlines).first.map { String($0).uppercased() } ?? "?"
    }

    var body: some View {
        // A photo that hasn't arrived yet (or has been removed) falls back to the initial.
        let picture = avatar == "photo" ? (image ?? photos.image(for: photo)) : nil
        return ZStack {
            if let picture {
                Image(uiImage: picture).resizable().scaledToFill()
            } else if let choice {
                detail(of: choice)
            } else {
                LinearGradient(colors: [Night.skyTop, Night.panel], startPoint: .top, endPoint: .bottom)
                Text(initial).font(Theme.display(size * 0.5, .medium)).foregroundStyle(Night.gold)
            }
        }
        .frame(width: size, height: size)
        .clipShape(Circle())
        // A gilt frame: a gold ring with a thin dark line inside it, like the card frames.
        .overlay(Circle().strokeBorder(Night.gold, lineWidth: max(1.5, size * 0.05)))
        .overlay(Circle().inset(by: max(1.5, size * 0.05)).strokeBorder(Night.panel.opacity(0.55), lineWidth: 0.75))
        .accessibilityHidden(true)
    }

    /// The chosen part of a card, filling the circle.
    private func detail(of choice: AvatarChoice) -> some View {
        let width = size * choice.zoom
        let height = width / TarotArt.aspect
        return Image(choice.asset)
            .resizable()
            .interpolation(.high)
            .frame(width: width, height: height)
            .offset(x: (0.5 - choice.focusX) * width, y: (0.5 - choice.focusY) * height)
            .frame(width: size, height: size)
    }
}

/// All the avatars to pick from, in a grid: your initial first, then the built-in ones. Everything is
/// visible at once, so nothing has to be discovered by scrolling.
struct AvatarPicker: View {
    @Binding var selection: String?
    /// Whose initial the first option shows.
    let name: String
    var size: CGFloat = 50
    /// Called after a new photo has been chosen and saved on the phone, so it can be uploaded.
    var onPhoto: () -> Void = {}
    @ObservedObject private var photos = AvatarPhotos.shared
    @State private var picked: PhotosPickerItem?

    var body: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: size + 8, maximum: size + 24), spacing: 10)], spacing: 12) {
            // Your own photo: choose one, or tap the one you have to use it again.
            if photos.own != nil { option("photo", label: "Your photo") }
            PhotosPicker(selection: $picked, matching: .images, photoLibrary: .shared()) {
                Image(systemName: photos.own == nil ? "camera.fill" : "arrow.triangle.2.circlepath.camera.fill")
                    .font(.system(size: size * 0.36))
                    .foregroundStyle(Theme.gold)
                    .frame(width: size, height: size)
                    .overlay(Circle().strokeBorder(style: StrokeStyle(lineWidth: 1.2, dash: [4, 3])).foregroundStyle(Theme.gold.opacity(0.8)))
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(photos.own == nil ? "Choose a photo" : "Choose a different photo")
            option(nil, label: "Your initial")
            ForEach(AvatarChoice.all) { choice in option(choice.id, label: choice.name) }
        }
        .onChange(of: picked) { _, item in
            guard let item else { return }
            Task {
                if let data = try? await item.loadTransferable(type: Data.self), photos.setOwn(from: data) {
                    // Switching to the photo uploads it; replacing the photo while it is already chosen needs telling.
                    if selection == "photo" { onPhoto() } else { selection = "photo" }
                }
                picked = nil
            }
        }
    }

    private func option(_ id: String?, label: String) -> some View {
        let selected = selection == id
        return Button { selection = id } label: {
            PersonAvatar(name: name.isEmpty ? "?" : name, avatar: id, image: id == "photo" ? photos.own : nil, size: size)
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
