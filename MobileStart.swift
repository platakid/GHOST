import UIKit
import Foundation
import SwiftUI
import Network
import CoreLocation
import Combine

// SPDX-License-Identifier: AGPL-3.0-only
extension Notification.Name {
    static let ghstxDeviceFailure = Notification.Name("ca.ghstx.deviceFailure")
    static let ghstxMobileResend = Notification.Name("ca.ghstx.mobileResend")
}

// Shared with the existing serial resend loop. No FFI handles cross queues.
enum GHSTXMobileMaintenance {
    private static let lock = NSLock()
    private static var enabled = false
    private static var held = false
    static func set(enabled newEnabled: Bool, held newHeld: Bool) {
        lock.lock(); defer { lock.unlock() }
        enabled = newEnabled; held = newHeld
    }
    static var state: (enabled: Bool, held: Bool) {
        lock.lock(); defer { lock.unlock() }
        return (enabled, held)
    }
}

private final class RadioPaths: ObservableObject {
    @Published var mobile: Bool?
    @Published var wifi: Bool?
    private let cell = NWPathMonitor(requiredInterfaceType: .cellular)
    private let wlan = NWPathMonitor(requiredInterfaceType: .wifi)
    init() {
        cell.pathUpdateHandler = { [weak self] p in self?.mobile = p.status == .satisfied }
        wlan.pathUpdateHandler = { [weak self] p in self?.wifi = p.status == .satisfied }
        cell.start(queue: .main)
        wlan.start(queue: .main)
    }
    deinit { cell.cancel(); wlan.cancel() }
}

enum GHSTXClashProfile {
    static let store = URL(string: "https://apps.apple.com/app/clash-mi/id6744321968")!
    static var file: URL? { Bundle.main.url(forResource: "GHSTX-clash", withExtension: "yaml") }
}

struct ClashSetup: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL
    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    Text("VPN local").font(.largeTitle.bold())
                    Text("À faire une seule fois. GHSTX utilise ce profil local pour joindre le service de développement de ton iPhone, pas pour modifier ton adresse IP publique.")
                    Button("Installer Clash Mi") { openURL(GHSTXClashProfile.store) }
                    if let file = GHSTXClashProfile.file {
                        ShareLink(item: file) { Label("Partager / enregistrer le profil", systemImage: "square.and.arrow.up") }
                    } else {
                        Text("Profil manquant. Réinstalle une version complète de GHSTX.").foregroundStyle(.orange)
                    }
                    Text("Enregistre le fichier GHSTX-clash.yaml dans Fichiers. Dans Clash Mi, ouvre My Profiles, touche +, importe ce fichier et sélectionne-le. Active ensuite le VPN et accepte la demande iOS.")
                    Text("Garde ce VPN actif. Désactive les autres VPN, dont l’ancien profil WireGuard. Aucun mot de passe Apple n’est nécessaire pour le profil.").foregroundStyle(.secondary)
                }.padding(25)
            }
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Fermer") { dismiss() } } }
        }.preferredColorScheme(.dark).tint(.mint).buttonStyle(.borderedProminent)
    }
}

struct MobileStart: View {
    let point: Point
    let accepted: () -> Void
    @StateObject private var path = RadioPaths()
    @ObservedObject private var tunnel = TunnelManager.shared
    @ObservedObject private var ddi = MountingProgress.shared
    @Environment(\.dismiss) private var dismiss
    private enum Phase { case ready, waitPause, connect, apply, restore, verify, done, failed }
    @State private var phase: Phase = .ready
    @State private var showSetup = false
    @State private var stableSince: Date?
    @State private var deadline = Date.distantFuture
    @State private var message = ""
    @State private var token = UUID()
    @State private var pending = false
    @State private var pointAccepted = false
    @State private var previouslyEnabled = false
    @State private var ownsMaintenance = false
    @State private var timedOut = false
    private let clock = Timer.publish(every: 0.5, on: .main, in: .common).autoconnect()
    private var mobileOnly: Bool { path.mobile == true && path.wifi == false }
    private var paused: Bool { path.mobile == false && path.wifi == false }
    private var working: Bool { phase == .connect || phase == .apply || phase == .verify }
    private var pairingReady: Bool { FileManager.default.fileExists(atPath: PairingFileStore.url.path) }
    private var filesReady: Bool {
        ["BuildManifest.plist", "Image.dmg", "Image.dmg.trustcache"].allSatisfy {
            FileManager.default.fileExists(atPath: URL.documentsDirectory.appendingPathComponent("DDI/"+$0).path)
        }
    }
    private var title: String {
        switch phase {
        case .ready: return "Données mobiles"
        case .waitPause: return "Coupe les données"
        case .connect: return "Connexion locale"
        case .apply: return "Application du point"
        case .restore: return "Réactive les données"
        case .verify: return "Vérification"
        case .done: return "Session confirmée"
        case .failed: return "Connexion à vérifier"
        }
    }
    private var instruction: String {
        switch phase {
        case .ready: return "Active le profil GHSTX dans Clash Mi, coupe le Wi-Fi dans Réglages et garde les données cellulaires actives. Choisis Démarrer."
        case .waitPause: return "Dans le centre de contrôle, coupe uniquement les données cellulaires. Garde le mode avion désactivé et Clash Mi connecté. Reviens ici : GHSTX continue automatiquement."
        case .connect: return "Connexion à ton iPhone et préparation du service de développement. Garde les données coupées et le VPN actif."
        case .apply: return timedOut ? "La commande est lente. Rétablis les données si nécessaire, mais attends son résultat avant de réessayer." : "Envoi du point au service de localisation. Patiente sans modifier le réseau."
        case .restore: return "Le service a accepté le point. Réactive les données cellulaires, laisse le Wi-Fi coupé, puis reviens ici."
        case .verify: return "GHSTX attend une réponse de la session déjà ouverte, sans créer un nouveau tunnel."
        case .done: return "Le service a répondu après le retour du réseau mobile. Vérifie la position dans Plans. Utilise GPS réel avant de couper le VPN."
        case .failed: return message + " Rétablis les données cellulaires avant de réessayer. Si le point a changé, utilise GPS réel et vérifie dans Plans."
        }
    }
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                HStack {
                    Image(systemName: "antenna.radiowaves.left.and.right").font(.title)
                    Text("GHSTX").font(.caption.bold()).tracking(2)
                    Spacer()
                    Button("Fermer") { dismiss() }.buttonStyle(.bordered).foregroundStyle(Color.primary).disabled(pending || phase == .connect || phase == .restore || phase == .verify)
                }.foregroundStyle(.mint)
                Text(title).font(.largeTitle.bold())
                Text(String(format: "%.6f, %.6f", point.latitude, point.longitude)).font(.body.monospacedDigit())
                HStack {
                    Label(path.mobile == nil ? "Détection" : path.mobile == true ? "Mobile disponible" : "Mobile indisponible", systemImage: "cellularbars")
                    Spacer()
                    Label(path.wifi == false ? "Sans Wi-Fi" : path.wifi == true ? "Wi-Fi disponible" : "Wi-Fi ?", systemImage: "wifi")
                }.font(.subheadline).padding().background(.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 18))
                Text(instruction).lineSpacing(4).fixedSize(horizontal: false, vertical: true)
                if working { ProgressView().tint(.mint) }
                switch phase {
                case .ready:
                    Button("Démarrer") { begin() }.disabled(!mobileOnly)
                    Button("Configurer Clash Mi") { showSetup = true }.buttonStyle(.bordered)
                    if !pairingReady { Text("Jumelage manquant : importe le fichier dans Connexion GPS.").foregroundStyle(.orange) }
                    else if !filesReady && !ddi.coolisMounted && !LocationSimulationSession.isOpen {
                        Text("Les fichiers de développement doivent finir de se télécharger avec Internet avant le démarrage.").foregroundStyle(.orange)
                    }
                case .waitPause:
                    Button("Annuler") { release(); phase = .ready }.buttonStyle(.bordered)
                case .failed:
                    Button("Réessayer") { reset() }.disabled(pending)
                    Button("Configurer Clash Mi") { showSetup = true }.buttonStyle(.bordered)
                case .done:
                    Button("Retour à la carte") { dismiss() }
                default: EmptyView()
                }
                Text("La pause coupe Internet, pas les appels. Les indicateurs mesurent les routes détectées, pas l’état exact des radios. Utilise uniquement ton propre iPhone de test. Une session peut s’arrêter si iOS suspend l’app ou si le VPN est coupé.")
                    .font(.footnote).foregroundStyle(.secondary)
            }.padding(25)
        }
        .buttonStyle(.borderedProminent).controlSize(.large).tint(.mint)
        .preferredColorScheme(.dark)
        .interactiveDismissDisabled(pending || phase == .connect || phase == .restore || phase == .verify)
        .sheet(isPresented: $showSetup) { ClashSetup() }
        .onReceive(clock) { _ in tick() }
        .onReceive(NotificationCenter.default.publisher(for: .ghstxDeviceFailure)) { note in
            if phase == .connect { fail((note.object as? String) ?? "Tunnel indisponible.") }
        }
        .onReceive(NotificationCenter.default.publisher(for: .ghstxMobileResend)) { note in
            guard phase == .verify, mobileOnly, let code = note.object as? Int32 else { return }
            if code == 0 && LocationSimulationSession.isOpen { phase = .done }
            else { fail("La session a été perdue pendant le retour des données. Reconnecte Clash Mi et refais la pause.") }
        }
        .onDisappear { release() }
    }
    private func begin() {
        guard mobileOnly, !pending else { return }
        guard pairingReady else { fail("Importe le jumelage dans Connexion GPS et active le mode développeur."); return }
        guard DeviceConnectionContext.targetIPAddress == DeviceConnectionContext.defaultTargetIPAddress else {
            fail("Dans les réglages de Connexion GPS, remets l’adresse de l’iPhone à sa valeur par défaut (10.7.0.1)."); return
        }
        guard filesReady || ddi.coolisMounted || LocationSimulationSession.isOpen else {
            fail("Attends la fin du téléchargement des fichiers de développement avec Internet."); return
        }
        previouslyEnabled = GHSTXMobileMaintenance.state.enabled
        ownsMaintenance = true
        GHSTXMobileMaintenance.set(enabled: true, held: true)
        phase = .waitPause
        stableSince = nil
    }
    private func reset() {
        guard !pending else { return }
        release()
        token = UUID(); stableSince = nil; timedOut = false; pointAccepted = false
        phase = .ready
    }
    private func release() {
        guard ownsMaintenance else { return }
        GHSTXMobileMaintenance.set(enabled: pointAccepted || previouslyEnabled, held: false)
        ownsMaintenance = false
    }
    private func fail(_ reason: String) {
        message = reason
        release()
        phase = .failed
    }
    private func stable(_ condition: Bool) -> Bool {
        guard condition else { stableSince = nil; return false }
        if let since = stableSince { return Date().timeIntervalSince(since) >= 2 }
        stableSince = Date()
        return false
    }
    private func tick() {
        guard UIApplication.shared.applicationState == .active else { return }
        switch phase {
        case .waitPause:
            if stable(paused) {
                stableSince = nil
                if LocationSimulationSession.isOpen || ddi.coolisMounted { send(); return }
                phase = .connect
                deadline = Date().addingTimeInterval(90)
                if tunnel.isConnected { ddi.pubMount() }
                else { startTunnelAfterPendingLocationCommands(showErrorUI: false) }
            }
        case .connect:
            guard paused else { fail("Le réseau a changé pendant la connexion."); return }
            if ddi.coolisMounted || LocationSimulationSession.isOpen { send() }
            else if Date() > deadline { fail("Tunnel ou DDI indisponible. Vérifie que Clash Mi est connecté et le mode développeur activé.") }
        case .apply:
            if Date() > deadline { timedOut = true }
        case .restore:
            if stable(mobileOnly) {
                guard LocationSimulationSession.isOpen else { fail("La session locale est fermée. Refais la pause avec Clash Mi actif."); return }
                GHSTXMobileMaintenance.set(enabled: true, held: false)
                phase = .verify
                deadline = Date().addingTimeInterval(25)
            }
        case .verify:
            guard mobileOnly else { fail("Le réseau mobile a changé."); return }
            if Date() > deadline { fail("Aucune réponse de la session après le retour des données. Vérifie dans Plans puis réessaie.") }
        default: break
        }
    }
    private func send() {
        guard !pending, paused else { return }
        pending = true
        phase = .apply
        deadline = Date().addingTimeInterval(45)
        let id = token
        UserDefaults.standard.removeObject(forKey: "ghstx.lastMobileError")
        let ticket = GHSTXCommand(point) { ok, reason in
            pending = false
            if ok { accepted(); pointAccepted = true }
            guard token == id else { return }
            guard ok else {
                let detail = reason ?? UserDefaults.standard.string(forKey: "ghstx.lastMobileError") ?? "Le moteur n’a pas fourni de détail."
                fail(detail)
                return
            }
            stableSince = nil
            phase = .restore
        }
        ticket.submit()
    }
}

// Automatic setup only on an associated Wi-Fi path; never compete with the mobile sheet.
func ghstxStartOnWiFi() {
    let monitor = NWPathMonitor(requiredInterfaceType: .wifi)
    monitor.pathUpdateHandler = { path in
        monitor.pathUpdateHandler = nil
        monitor.cancel()
        guard path.status == .satisfied, !GHSTXMobileMaintenance.state.enabled,
              !LocationSimulationSession.isOpen, !LocationSimulationSession.isMaintained else { return }
        startTunnelInBackground(showErrorUI: false)
    }
    monitor.start(queue: .main)
}


// Manual setup retry must not try a cellular handshake before the user
// has completed the guided pause.
func ghstxRetryOnWiFi(onUnavailable: @escaping () -> Void) {
    let monitor = NWPathMonitor(requiredInterfaceType: .wifi)
    monitor.pathUpdateHandler = { path in
        monitor.pathUpdateHandler = nil
        monitor.cancel()
        guard path.status == .satisfied, !GHSTXMobileMaintenance.state.enabled,
              !LocationSimulationSession.isOpen, !LocationSimulationSession.isMaintained else {
            onUnavailable()
            return
        }
        markTunnelDisconnected()
        startTunnelAfterPendingLocationCommands()
    }
    monitor.start(queue: .main)
}
