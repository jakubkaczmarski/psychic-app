import SwiftUI

@main
struct AsFateApp: App {
    @UIApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @StateObject private var app = AppState()
    @StateObject private var store = Store()
    @Environment(\.scenePhase) private var scenePhase

    init() { Analytics.start() }

    var body: some Scene {
        WindowGroup {
            RootView()
                .environmentObject(app)
                .environmentObject(store)
                // Fate+ follows the App Store's verified subscriptions, checked at launch and on every change.
                .task { [app] in store.start { app.setPlusEntitlement($0) } }
                .preferredColorScheme(.dark)
                .tint(Theme.gold)
                // Tapping a morning message opens your psychic with today's card.
                .onReceive(NotificationCenter.default.publisher(for: .openDailyCard)) { _ in
                    app.askAboutDailyCard()
                }
                // Push notifications: the token from iOS, a tap on one, and one arriving while the app is open.
                .onReceive(NotificationCenter.default.publisher(for: .pushTokenReceived)) { note in
                    if let token = note.object as? String { app.pushTokenReceived(token) }
                }
                .onReceive(NotificationCenter.default.publisher(for: .openPairFromPush)) { note in
                    if let code = note.object as? String { app.openPairFromPush(code: code) }
                }
                .onReceive(NotificationCenter.default.publisher(for: .pairPushArrived)) { _ in
                    app.refreshOpenPairs()
                    Task { try? await app.refreshFriends() }
                }
        }
        .onChange(of: scenePhase) { _, phase in
            // Keep a week of morning messages queued up.
            // The phones-held-together easter egg only runs while the app is on screen.
            app.updateNearby(active: phase == .active)
            if phase == .active {
                app.refreshMorningMessages()
                app.syncPhotos()
                // A friend may have drawn their card while the app was closed.
                app.refreshOpenPairs()
                app.checkAppleCredential()
                app.registerForPushIfAllowed()
                // Friends' cards of the day and invitations change while the app is closed.
                Task { try? await app.refreshFriends() }
                Analytics.appBecameActive()
            }
        }
    }
}

struct RootView: View {
    @EnvironmentObject var app: AppState

    var body: some View {
        ZStack {
            NightSky().ignoresSafeArea()
            if app.onboarded {
                NavigationStack(path: $app.path) {
                    HomeView()
                        .navigationDestination(for: Route.self) { route in
                            switch route {
                            case .profile(let id): ProfileView(psychic: Catalog.psychic(id))
                            case .chat(let id): ChatView(psychic: Catalog.psychic(id))
                            case .readings: ReadingsView()
                            case .pairStart: PairStartView()
                            case .pairJoin(let code): PairJoinView(code: code)
                            case .pair(let id): PairView(id: id)
                            case .pairWith(let friendID): PairStartView(friendID: friendID)
                            case .friends: FriendsView()
                            case .friendInvite(let code): FriendInviteView(code: code)
                            }
                        }
                }
            } else {
                OnboardingView()
                    .transition(.opacity)
            }
        }
        .overlay { NearbyConstellation() }
        .animation(.easeInOut(duration: 0.3), value: app.onboarded)
        .onChange(of: app.account) { _, _ in app.updateNearby(active: true) }
        .onChange(of: app.onboarded) { _, _ in app.updateNearby(active: true) }
        .task { app.updateNearby(active: true) }
        // An invite to a reading for two (asfate://pair/<code>) or to be friends (asfate://friend/<code>).
        .onOpenURL { app.openLink($0) }
        // A link opened before onboarding was finished waits until the app is ready for it.
        .onChange(of: app.onboarded) { _, onboarded in
            if onboarded { app.openPendingLink() }
        }
    }
}
