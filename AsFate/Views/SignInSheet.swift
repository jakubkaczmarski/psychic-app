import AuthenticationServices
import SwiftUI

/// Asks for Sign in with Apple, saying why, and lets the person pick their icon for the new account. Shown when someone starts or joins a reading for two,
/// and from Settings. `onSignedIn` runs once the account is ready, so the step that needed it can carry on.
struct SignInSheet: View {
    @EnvironmentObject var app: AppState
    @Environment(\.dismiss) private var dismiss
    var onSignedIn: () -> Void = {}
    @State private var nonce = SignInNonce()
    @State private var working = false
    @State private var problem: String?

    var body: some View {
        // The explanation and the icons scroll; the buttons stay put at the bottom, so nothing is
        // squeezed or cut off on a small phone.
        ScrollView {
          VStack(alignment: .leading, spacing: 22) {
            OnboardingHeader(
                eyebrow: "One quick step",
                title: "Sign in to read with a friend",
                subtitle: "An account keeps your readings for two together and lets your friend's card find you. Reading on your own never needs one."
            )

            VStack(alignment: .leading, spacing: 12) {
                point("person.crop.circle.badge.checkmark", "No password, and no email asked for.")
                point("lock", "We keep your first name and an ID from Apple. Nothing else.")
                point("trash", "You can delete the account in Settings whenever you like.")
            }

            VStack(alignment: .leading, spacing: 8) {
                Text("Pick your icon")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(Theme.textSoft)
                AvatarPicker(selection: $app.avatarID, name: app.userName.trimmingCharacters(in: .whitespaces)) { app.uploadAvatarPhoto() }
                Text("It's how friends see you: one of these, or your own photo. You can change it in Settings.")
                    .font(.system(size: 13))
                    .foregroundStyle(Theme.muted)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if let problem { PairNotice(text: problem) }
          }
          .padding(.horizontal, 24)
          .padding(.top, 32)
          .padding(.bottom, 12)
          .frame(maxWidth: 560)
          .frame(maxWidth: .infinity)
        }
        .safeAreaInset(edge: .bottom) { buttons }
        .background(NightSky().ignoresSafeArea())
        .presentationDetents([.large])
        .preferredColorScheme(.dark)
    }

    private var buttons: some View {
        VStack(spacing: 6) {
            SignInWithAppleButton(.signIn) { request in
                // No name or email is requested: the first name typed in the app is the one used.
                request.requestedScopes = []
                request.nonce = nonce.hashed
            } onCompletion: { result in
                finish(result)
            }
            .signInWithAppleButtonStyle(.white)
            .frame(height: 54)
            .clipShape(Theme.chip)
            .disabled(working)
            .opacity(working ? 0.5 : 1)

            #if DEBUG
            Button("Debug: carry on without signing in") {
                app.debugSkipSignIn = true
                dismiss()
                onSignedIn()
            }
            .font(.system(size: 14))
            .foregroundStyle(Theme.muted)
            .frame(maxWidth: .infinity, minHeight: 44)
            #endif

            Button("Not now") { dismiss() }
                .font(.system(size: 16, weight: .medium))
                .foregroundStyle(Theme.gold)
                .frame(maxWidth: .infinity, minHeight: 44)
        }
        .padding(.horizontal, 24)
        .padding(.top, 10)
        .padding(.bottom, 8)
        .frame(maxWidth: 560)
        .frame(maxWidth: .infinity)
        .background(Night.skyBottom)
    }

    private func point(_ symbol: String, _ text: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Image(systemName: symbol)
                .font(.system(size: 16))
                .foregroundStyle(Theme.gold)
                .frame(width: 24)
                .accessibilityHidden(true)
            Text(text)
                .font(.system(size: 16))
                .foregroundStyle(Theme.textSoft)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func finish(_ result: Result<ASAuthorization, Error>) {
        switch result {
        case .failure(let error):
            // Closing Apple's sheet isn't a problem worth a message.
            if (error as? ASAuthorizationError)?.code != .canceled {
                problem = "Apple couldn't sign you in. Try again."
            }
            nonce = SignInNonce()
        case .success(let authorization):
            guard let credential = authorization.credential as? ASAuthorizationAppleIDCredential else {
                problem = "Apple couldn't sign you in. Try again."
                return
            }
            problem = nil
            working = true
            let used = nonce
            Task {
                do {
                    try await app.signIn(with: credential, nonce: used)
                    dismiss()
                    onSignedIn()
                } catch {
                    problem = error.localizedDescription
                    // Each attempt gets its own value, so an identity token can't be used twice.
                    nonce = SignInNonce()
                }
                working = false
            }
        }
    }
}
