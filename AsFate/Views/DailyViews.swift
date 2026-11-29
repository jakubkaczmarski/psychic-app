import SwiftUI

/// Explains morning messages before iOS asks for notification permission.
struct MorningMessagesPrimer: View {
    @EnvironmentObject var app: AppState
    @Environment(\.dismiss) private var dismiss
    @State private var asking = false

    var body: some View {
        let p = app.matchedPsychic
        let name = app.userName.trimmingCharacters(in: .whitespaces)
        let tomorrow = Calendar.current.date(byAdding: .day, value: 1, to: Date()) ?? Date()

        VStack(spacing: 0) {
            ScrollView {
                VStack(spacing: 24) {
                    AvatarView(psychic: p, size: 96)
                        .padding(.top, 36)
                    VStack(spacing: 10) {
                        Text("Start each day with \(p.short).")
                            .font(Theme.display(30, .medium))
                            .foregroundStyle(Theme.textBright)
                            .multilineTextAlignment(.center)
                        Text("Every morning \(p.short) turns a card for you and sends a short message about your day.")
                            .font(.system(size: 16))
                            .foregroundStyle(Theme.muted)
                            .multilineTextAlignment(.center)
                    }

                    // A preview of tomorrow's actual message.
                    HStack(alignment: .top, spacing: 12) {
                        AvatarView(psychic: p, size: 38)
                        VStack(alignment: .leading, spacing: 3) {
                            HStack {
                                Text(p.name).font(.system(size: 14, weight: .semibold)).foregroundStyle(Theme.textBright)
                                Spacer()
                                Text("\(MorningMessages.hour):00").font(.system(size: 12)).foregroundStyle(Theme.faint)
                            }
                            Text(Daily.morningMessage(psychicID: p.id, name: name,
                                                      card: Daily.card(on: tomorrow, seed: app.dailySeed), on: tomorrow))
                                .font(.system(size: 14))
                                .foregroundStyle(Theme.text)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    .padding(14)
                    .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: Theme.radius))
                    .overlay(RoundedRectangle(cornerRadius: Theme.radius).stroke(Theme.border, lineWidth: 1))
                    .accessibilityElement(children: .combine)
                    .accessibilityLabel("Example message from \(p.name)")

                    VStack(alignment: .leading, spacing: 12) {
                        point("sun.horizon", "One message a day, at \(MorningMessages.hour):00")
                        point("flame", "Keeps your daily streak going")
                        point("hand.raised", "Turn it off any time in Settings")
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .padding(.horizontal, 24)
            }

            OnboardingFooter {
                Button {
                    asking = true
                    Task {
                        _ = await app.enableMorningMessages()
                        asking = false
                        dismiss()
                    }
                } label: {
                    HStack {
                        Text("Send me morning messages")
                        if asking { ProgressView().tint(Theme.onGold) }
                    }
                }
                .buttonStyle(GoldButtonStyle())
                .disabled(asking)
                Button("Not now") {
                    app.morningPromptDismissed = true
                    dismiss()
                }
                .font(.system(size: 15))
                .foregroundStyle(Theme.muted)
                .frame(minHeight: 44)
            }
        }
        .background(NightSky().ignoresSafeArea())
        .preferredColorScheme(.dark)
    }

    private func point(_ symbol: String, _ text: String) -> some View {
        HStack(spacing: 12) {
            Image(systemName: symbol).foregroundStyle(Theme.gold).frame(width: 24)
            Text(text).font(.system(size: 16)).foregroundStyle(Theme.text)
        }
    }
}
