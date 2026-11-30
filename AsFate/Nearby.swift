import CoreBluetooth
import MultipeerConnectivity
import NearbyInteraction
import SwiftUI
import UIKit
import os

/// Debug builds log each step of the hand-over, to follow it on two devices at once.
private func nearbyLog(_ message: @autoclosure () -> String) {
    #if DEBUG
    let text = message()
    Logger(subsystem: "com.jakubkaczmarski.asfate", category: "nearby").notice("\(text, privacy: .public)")
    #endif
}

// The phones-held-together easter egg. When two people both have the app open and bring their phones
// close, the stars on both screens drift toward each other, a heartbeat speeds up, and when the phones
// nearly touch a constellation joins the two screens and a reading for two starts, with no link.
//
// How it works:
//  1. The two apps find each other over Bluetooth or local Wi-Fi (MultipeerConnectivity) and swap a
//     hello: a name, and the token Nearby Interaction needs. This part works offline.
//  2. Distance and direction come from Nearby Interaction (ultra-wideband).
//  3. Phones without that chip fall back to Bluetooth signal strength, which only tells close from
//     far: they get the final moment without the build-up.
//  4. On touch, one phone (the one with the smaller tag, so both agree) starts a reading for two on
//     the server and hands the other its code over the same connection.
//
// Nothing in the interface explains it. It runs only after "notice friends nearby" is switched on.

/// How strongly, and which way, the stars are being pulled toward the other phone.
struct NearbyPull: Equatable {
    /// 0 when the other phone is about an arm's length away, 1 when the phones touch.
    var strength: CGFloat
    /// Unit vector on the screen (y pointing down) toward the other phone.
    var direction: CGVector
}

@MainActor
final class Nearby: NSObject, ObservableObject {
    static let shared = Nearby()

    /// The person switched on "notice friends nearby". Saved; nothing runs without it.
    @Published var isOn: Bool = UserDefaults.standard.bool(forKey: "nearbyOn") {
        didSet {
            UserDefaults.standard.set(isOn, forKey: "nearbyOn")
            refresh()
        }
    }
    /// Set while another phone is within reach; the night sky reads it.
    @Published private(set) var pull: NearbyPull?
    /// Set for the moment the two screens join: the direction the constellation runs in.
    @Published private(set) var joining: CGVector?

    /// The app, which starts and joins the reading. Set once at launch.
    weak var app: AppState?
    /// The app is on screen and the person may read with friends. Set by the app as things change.
    var allowed = false { didSet { if allowed != oldValue { refresh() } } }

    // Within this many metres the phones count as touching, for this many readings in a row.
    private static let touchDistance: Float = 0.10
    private static let touchReadings = 3
    /// The pull starts at about an arm's length.
    private static let reach: Float = 1.2
    /// Bluetooth signal this strong (dBm, averaged) means the phones are a few centimetres apart.
    private static let touchSignal = -42.0
    /// After a reading, the phones ignore each other for a while, so one meeting gives one reading.
    private static let cooldown: TimeInterval = 10 * 60
    private static let serviceType = "asfate-pair"

    /// A random name for this launch. The phone with the smaller one invites, and starts the reading.
    private let tag = String(UUID().uuidString.prefix(8)).lowercased()
    private lazy var peerID = MCPeerID(displayName: tag)
    private var session: MCSession?
    private var advertiser: MCNearbyServiceAdvertiser?
    private var browser: MCNearbyServiceBrowser?
    private var peer: (id: MCPeerID, name: String)?

    private var ranging: NISession?
    private var beacon: ProximityBeacon?
    private var closeCount = 0
    private var busy = false
    private var lastReading = Date.distantPast
    private var lastDirection = CGVector(dx: 0, dy: -1)
    private var heartbeat: Task<Void, Never>?
    private var running = false

    private struct Message: Codable {
        enum Kind: String, Codable { case hello, touch, start }
        var kind: Kind
        var name: String?
        /// This phone's Nearby Interaction token, archived. Missing on phones without ultra-wideband.
        var token: Data?
        var code: String?
    }

    // MARK: Starting and stopping

    private func refresh() {
        if isOn && allowed { start() } else { stop() }
    }

    private func start() {
        guard !running else { return }
        running = true
        let session = MCSession(peer: peerID, securityIdentity: nil, encryptionPreference: .required)
        session.delegate = self
        self.session = session
        let advertiser = MCNearbyServiceAdvertiser(peer: peerID, discoveryInfo: nil, serviceType: Self.serviceType)
        advertiser.delegate = self
        advertiser.startAdvertisingPeer()
        self.advertiser = advertiser
        let browser = MCNearbyServiceBrowser(peer: peerID, serviceType: Self.serviceType)
        browser.delegate = self
        browser.startBrowsingForPeers()
        self.browser = browser
    }

    private func stop() {
        guard running else { return }
        running = false
        advertiser?.stopAdvertisingPeer()
        browser?.stopBrowsingForPeers()
        session?.disconnect()
        advertiser = nil
        browser = nil
        session = nil
        forgetPeer()
    }

    private func forgetPeer() {
        peer = nil
        ranging?.invalidate()
        ranging = nil
        beacon?.stop()
        beacon = nil
        closeCount = 0
        setPull(nil)
    }

    // MARK: The hello, and choosing how to measure

    private var myName: String {
        let name = (app?.account?.name ?? "").isEmpty ? (app?.userName ?? "") : (app?.account?.name ?? "")
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? "A friend" : trimmed
    }

    private func send(_ message: Message) {
        guard let session, let peer, let data = try? JSONEncoder().encode(message) else { return }
        try? session.send(data, toPeers: [peer.id], with: .reliable)
    }

    private func connected(to id: MCPeerID) {
        guard peer == nil else { return }
        nearbyLog("connected to \(id.displayName), I am \(self.tag)")
        peer = (id, "A friend")
        var hello = Message(kind: .hello, name: myName)
        if NISession.deviceCapabilities.supportsPreciseDistanceMeasurement && !Self.debugRamp {
            let ranging = NISession()
            ranging.delegate = self
            self.ranging = ranging
            if let token = ranging.discoveryToken {
                hello.token = try? NSKeyedArchiver.archivedData(withRootObject: token, requiringSecureCoding: true)
            }
        }
        send(hello)
    }

    private func received(_ message: Message, from id: MCPeerID) {
        nearbyLog("received \(message.kind.rawValue) from \(id.displayName), known peer: \(self.peer?.id.displayName ?? "none")")
        guard let current = peer, current.id == id else { return }
        switch message.kind {
        case .hello:
            peer = (id, message.name?.trimmingCharacters(in: .whitespacesAndNewlines).prefix(40).description ?? "A friend")
            let theirs = message.token.flatMap { try? NSKeyedUnarchiver.unarchivedObject(ofClass: NIDiscoveryToken.self, from: $0) }
            if let ranging, let theirs {
                ranging.run(NINearbyPeerConfiguration(peerToken: theirs))
            } else {
                // One of the two has no ultra-wideband: listen for how strong the other's Bluetooth signal is.
                ranging?.invalidate()
                ranging = nil
                startFallback(peerTag: id.displayName)
            }
        case .touch:
            touched(detectedHere: false)
        case .start:
            guard let code = message.code else { return }
            Task {
                await finish {
                    let problem = await self.app?.joinNearbyPair(code: code)
                    nearbyLog("joined \(code): \(problem ?? "ok")")
                }
            }
        }
    }

    /// Debug builds in the simulator, launched with -debugNearbyRamp YES: ignore the simulator's own
    /// Nearby Interaction (which reports two simulators as touching) and pretend the phones come together
    /// over a few seconds, so the stars, the heartbeat and the hand-over can be watched.
    private static var debugRamp: Bool {
        #if DEBUG && targetEnvironment(simulator)
        UserDefaults.standard.bool(forKey: "debugNearbyRamp")
        #else
        false
        #endif
    }

    private func startFallback(peerTag: String) {
        #if DEBUG && targetEnvironment(simulator)
        if Self.debugRamp {
            Task { [weak self] in
                for step in 0...70 {
                    try? await Task.sleep(for: .milliseconds(100))
                    guard let self, self.peer != nil else { return }
                    self.measured(distance: max(0.04, 1.4 - Float(step) * 0.02), direction: CGVector(dx: 0, dy: -1))
                }
            }
        }
        #else
        let beacon = ProximityBeacon(myTag: tag, peerTag: peerTag) { [weak self] signal in
            Task { @MainActor in self?.heard(signal: signal) }
        }
        beacon.start()
        self.beacon = beacon
        #endif
    }

    // MARK: Distance

    private func measured(distance: Float, direction: CGVector?) {
        guard peer != nil, !busy, Date().timeIntervalSince(lastReading) > Self.cooldown else { return }
        if let direction { lastDirection = direction }
        let strength = CGFloat(max(0, min(1, (Self.reach - distance) / Self.reach)))
        setPull(strength > 0.02 ? NearbyPull(strength: strength, direction: lastDirection) : nil)
        closeCount = distance <= Self.touchDistance ? closeCount + 1 : 0
        if closeCount >= Self.touchReadings { touched(detectedHere: true) }
    }

    /// Bluetooth only tells close from far, so there is no build-up: just the moment itself.
    private func heard(signal: Double) {
        guard peer != nil, !busy, Date().timeIntervalSince(lastReading) > Self.cooldown else { return }
        closeCount = signal >= Self.touchSignal ? closeCount + 1 : 0
        if closeCount >= Self.touchReadings { touched(detectedHere: true) }
    }

    private func setPull(_ new: NearbyPull?) {
        guard pull != new else { return }
        pull = new
        if new == nil {
            heartbeat?.cancel()
            heartbeat = nil
        } else if heartbeat == nil {
            heartbeat = Task { [weak self] in await self?.beat() }
        }
    }

    /// A two-part thump, like a pulse, that quickens as the phones close in.
    private func beat() async {
        let thump = UIImpactFeedbackGenerator(style: .soft)
        while !Task.isCancelled, let strength = pull?.strength {
            if strength > 0.08 {
                thump.impactOccurred(intensity: 0.45 + 0.55 * strength)
                try? await Task.sleep(for: .milliseconds(130))
                thump.impactOccurred(intensity: 0.25 + 0.35 * strength)
            }
            try? await Task.sleep(for: .milliseconds(Int(1100 - 850 * strength)))
        }
    }

    // MARK: The moment

    /// The phones touched. Both show the constellation; the one with the smaller tag starts the reading.
    private func touched(detectedHere: Bool) {
        nearbyLog("touched, detected here: \(detectedHere), busy: \(self.busy), peer: \(self.peer?.id.displayName ?? "none")")
        guard !busy, let peer, Date().timeIntervalSince(lastReading) > Self.cooldown else { return }
        busy = true
        closeCount = 0
        setPull(nil)
        if detectedHere { send(Message(kind: .touch)) }
        joining = lastDirection
        UINotificationFeedbackGenerator().notificationOccurred(.success)

        guard tag < peer.id.displayName else { return } // the other phone starts it and sends the code
        let name = peer.name
        Task {
            await finish {
                let code = await self.app?.startNearbyPair(with: name)
                nearbyLog("started reading: \(code ?? "failed"), peer still here: \(self.peer != nil)")
                guard let code else { return }
                self.send(Message(kind: .start, code: code))
            }
        }
    }

    /// Lets the constellation play, does the work, then clears the moment and starts the cooldown.
    private func finish(_ work: @escaping () async -> Void) async {
        if joining == nil { joining = lastDirection }
        busy = true
        async let done: Void = work()
        try? await Task.sleep(for: .milliseconds(1900))
        await done
        joining = nil
        lastReading = Date()
        busy = false
    }
}

// MARK: - Finding each other

extension Nearby: MCNearbyServiceBrowserDelegate, MCNearbyServiceAdvertiserDelegate, MCSessionDelegate {
    nonisolated func browser(_ browser: MCNearbyServiceBrowser, foundPeer peerID: MCPeerID, withDiscoveryInfo info: [String: String]?) {
        Task { @MainActor in
            // Only one of the two invites, so they don't both connect at once. One friend at a time.
            guard let session, peer == nil, session.connectedPeers.isEmpty, tag < peerID.displayName else { return }
            browser.invitePeer(peerID, to: session, withContext: nil, timeout: 10)
        }
    }

    nonisolated func browser(_ browser: MCNearbyServiceBrowser, lostPeer peerID: MCPeerID) {}
    nonisolated func browser(_ browser: MCNearbyServiceBrowser, didNotStartBrowsingForPeers error: Error) {}
    nonisolated func advertiser(_ advertiser: MCNearbyServiceAdvertiser, didNotStartAdvertisingPeer error: Error) {}

    nonisolated func advertiser(_ advertiser: MCNearbyServiceAdvertiser, didReceiveInvitationFromPeer peerID: MCPeerID,
                                withContext context: Data?, invitationHandler: @escaping (Bool, MCSession?) -> Void) {
        Task { @MainActor in
            let free = peer == nil && (session?.connectedPeers.isEmpty ?? false)
            invitationHandler(free, free ? session : nil)
        }
    }

    nonisolated func session(_ session: MCSession, peer peerID: MCPeerID, didChange state: MCSessionState) {
        Task { @MainActor in
            switch state {
            case .connected: connected(to: peerID)
            case .notConnected:
                nearbyLog("lost \(peerID.displayName)")
                if peer?.id == peerID { forgetPeer() }
            default: break
            }
        }
    }

    nonisolated func session(_ session: MCSession, didReceive data: Data, fromPeer peerID: MCPeerID) {
        guard data.count < 4000, let message = try? JSONDecoder().decode(Message.self, from: data) else { return }
        Task { @MainActor in received(message, from: peerID) }
    }

    nonisolated func session(_ session: MCSession, didReceive stream: InputStream, withName streamName: String, fromPeer peerID: MCPeerID) {}
    nonisolated func session(_ session: MCSession, didStartReceivingResourceWithName resourceName: String, fromPeer peerID: MCPeerID, with progress: Progress) {}
    nonisolated func session(_ session: MCSession, didFinishReceivingResourceWithName resourceName: String, fromPeer peerID: MCPeerID, at localURL: URL?, withError error: Error?) {}
}

// MARK: - Ultra-wideband distance

extension Nearby: NISessionDelegate {
    nonisolated func session(_ session: NISession, didUpdate nearbyObjects: [NINearbyObject]) {
        guard let object = nearbyObjects.first, let distance = object.distance else { return }
        // Direction in the phone's own frame: x to the right of the screen, y toward its top.
        var direction: CGVector?
        if let d = object.direction {
            let length = max(0.001, (d.x * d.x + d.y * d.y).squareRoot())
            direction = CGVector(dx: CGFloat(d.x / length), dy: CGFloat(-d.y / length))
        } else if let angle = object.horizontalAngle {
            direction = CGVector(dx: CGFloat(sin(angle)), dy: CGFloat(-cos(angle)))
        }
        Task { @MainActor in measured(distance: distance, direction: direction) }
    }

    nonisolated func session(_ session: NISession, didRemove nearbyObjects: [NINearbyObject], reason: NINearbyObject.RemovalReason) {
        Task { @MainActor in
            closeCount = 0
            setPull(nil)
        }
    }

    nonisolated func sessionSuspensionEnded(_ session: NISession) {
        // Tokens can't be reused after a suspension: drop the connection and let the phones find each other again.
        Task { @MainActor in
            if running {
                stop()
                start()
            }
        }
    }

    nonisolated func session(_ session: NISession, didInvalidateWith error: Error) {
        Task { @MainActor in
            if ranging === session {
                ranging = nil
                setPull(nil)
            }
        }
    }
}

// MARK: - Bluetooth fallback

/// Advertises this phone and listens for one other, reporting how strong its signal is (dBm, smoothed).
/// Used when either phone has no ultra-wideband chip.
final class ProximityBeacon: NSObject, CBCentralManagerDelegate, CBPeripheralManagerDelegate {
    private static let service = CBUUID(string: "6B1D4F0E-3C52-4E0B-9E7A-A5FA7E000001")
    private let myTag: String
    private let peerTag: String
    private let onSignal: (Double) -> Void
    private var central: CBCentralManager?
    private var peripheral: CBPeripheralManager?
    private var recent: [Double] = []

    init(myTag: String, peerTag: String, onSignal: @escaping (Double) -> Void) {
        self.myTag = myTag
        self.peerTag = peerTag
        self.onSignal = onSignal
    }

    func start() {
        central = CBCentralManager(delegate: self, queue: nil)
        peripheral = CBPeripheralManager(delegate: self, queue: nil)
    }

    func stop() {
        central?.stopScan()
        peripheral?.stopAdvertising()
        central = nil
        peripheral = nil
    }

    func peripheralManagerDidUpdateState(_ manager: CBPeripheralManager) {
        guard manager.state == .poweredOn else { return }
        manager.startAdvertising([CBAdvertisementDataServiceUUIDsKey: [Self.service], CBAdvertisementDataLocalNameKey: myTag])
    }

    func centralManagerDidUpdateState(_ manager: CBCentralManager) {
        guard manager.state == .poweredOn else { return }
        // Every advertisement, not just the first, so the signal strength keeps updating.
        manager.scanForPeripherals(withServices: [Self.service], options: [CBCentralManagerScanOptionAllowDuplicatesKey: true])
    }

    func centralManager(_ manager: CBCentralManager, didDiscover peripheral: CBPeripheral,
                        advertisementData: [String: Any], rssi: NSNumber) {
        // 127 means "no reading".
        guard advertisementData[CBAdvertisementDataLocalNameKey] as? String == peerTag, rssi.intValue != 127 else { return }
        recent.append(rssi.doubleValue)
        if recent.count > 5 { recent.removeFirst() }
        if recent.count >= 3 { onSignal(recent.reduce(0, +) / Double(recent.count)) }
    }
}
