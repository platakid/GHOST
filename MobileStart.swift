import UIKit
import Foundation
import SwiftUI
import Network
import CoreLocation
import Combine

extension Notification.Name {
    static let ghstxDeviceFailure = Notification.Name("ca.ghstx.deviceFailure")
}

// SPDX-License-Identifier: AGPL-3.0-only
// A constrained monitor reports an available cellular route, not the radio generation.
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

struct MobileStart: View {
    let point: Point
    let accepted: () -> Void
    @StateObject private var path = RadioPaths()
    @ObservedObject private var tunnel = TunnelManager.shared
    @ObservedObject private var ddi = MountingProgress.shared
    @Environment(\.dismiss) private var dismiss
    private enum Phase { case ready, offline, connecting, applying, restore, checking, done, failed }
    @State private var phase = Phase.ready
    @State private var offline = false
    @State private var dataPause = false
    @State private var directOnly = false
    @State private var stableSince: Date?
    @State private var message = ""
    @State private var deadline = Date.distantFuture
    @State private var token = UUID()
    @State private var sent = false
    private let clock = Timer.publish(every: 0.5, on: .main, in: .common).autoconnect()
    private var mobileOnly: Bool { path.mobile == true && path.wifi == false }
    private var disconnected: Bool { path.mobile == false && path.wifi == false }
    private var busy: Bool { phase == .connecting || phase == .applying || phase == .checking }
    private var filesReady: Bool {
        ["BuildManifest.plist","Image.dmg","Image.dmg.trustcache"].allSatisfy {
            FileManager.default.fileExists(atPath: URL.documentsDirectory.appendingPathComponent("DDI/"+$0).path)
        }
    }
    private var instruction: String {
        switch phase {
        case .ready: return "Coupe le Wi-Fi dans Réglages. Active les données mobiles et le tunnel GHSTX dans WireGuard. Appliquer ce point peut changer la position reçue par les autres apps."
        case .offline:
            if dataPause { return "Dans le centre de contrôle, coupe seulement les données cellulaires. Garde le mode avion désactivé, le Wi-Fi coupé et WireGuard actif. Reviens ici pour appliquer le point." }
            return "Active le mode avion en gardant le Wi-Fi coupé. Les appels et Internet seront interrompus. Reviens ici puis confirme. Si WireGuard se coupe, rétablis le réseau et réessaie."
        case .connecting: return "Connexion à cet iPhone et préparation des composants de développement…"
        case .applying: return "Envoi du point au service de localisation…"
        case .restore:
            if dataPause { return "Point accepté. Réactive maintenant les données cellulaires. Laisse le Wi-Fi coupé et reviens ici pour vérifier la session." }
            return "Point accepté. Désactive le mode avion si nécessaire, garde le Wi-Fi coupé et attends le retour des données mobiles. Laisse WireGuard actif."
        case .checking: return "Vérification de la session ouverte sur le réseau mobile…"
        case .done: return "Le moteur a accepté le point avec les données mobiles actives. Vérifie la position dans Plans. Utilise GPS réel avant de couper le tunnel."
        case .failed: return message + " Rétablis les données cellulaires et désactive le mode avion si nécessaire. Vérifie dans Plans et utilise GPS réel si la position a changé."
        }
    }
    var body: some View {
        ScrollView {
            VStack(alignment: .leading,spacing: 21) {
                HStack {
                    Image(systemName: "antenna.radiowaves.left.and.right").font(.title)
                    Text("GHSTX   /   0.5.2").font(.caption.bold()).tracking(2)
                    Spacer()
                    Button("Fermer") { dismiss() }.disabled(busy)
                }.foregroundStyle(Color.mint)
                Text("Données mobiles").font(.largeTitle.bold())
                Text(String(format:"%.6f, %.6f",point.latitude,point.longitude)).font(.body.monospacedDigit())
                HStack {
                    Label(path.mobile == nil ? "Détection" : path.mobile == true ? "4G / 5G / LTE" : "Sans données",systemImage:"cellularbars")
                    Spacer()
                    Label(path.wifi == false ? "Wi-Fi coupé" : path.wifi == true ? "Wi-Fi actif" : "Wi-Fi ?",systemImage:"wifi")
                }.font(.subheadline).padding().background(.white.opacity(0.08),in:RoundedRectangle(cornerRadius:18))
                Text(instruction).font(.body).lineSpacing(4).fixedSize(horizontal:false,vertical:true)
                if busy {
                    HStack {
                        ProgressView()
                        Text(deadline,style:.timer).monospacedDigit()
                    }
                }
                if phase == .ready {
                    Button("Essai direct · sans coupure") { begin(false, direct:true) }.disabled(!mobileOnly)
                    Text("Si le DDI est déjà actif sur cet iPhone, cet essai demande le point sans rouvrir une connexion pour contrôler le montage. Le jumelage iOS reste nécessaire.").font(.footnote).foregroundStyle(.secondary)
                    Button("Pause des données · sans mode avion") {
                        if prepared(direct:true) { dataPause = true; phase = .offline }
                    }.disabled(!mobileOnly)
                    Button("Préparer le DDI et appliquer") { begin(false) }.buttonStyle(.bordered).disabled(!mobileOnly)
                    Button("Essayer avec le mode avion") {
                        if prepared() { phase = .offline }
                    }.buttonStyle(.bordered).disabled(!mobileOnly)
                } else if phase == .offline {
                    Button(dataPause ? "Données coupées · appliquer" : "Mode avion activé · appliquer") { begin(true, direct:dataPause) }.disabled(!disconnected)
                } else if phase == .done || phase == .failed {
                    Button("Retour à la carte") { dismiss() }
                }
                Text("La pause interrompt Internet. Le premier démarrage peut télécharger des fichiers via ton forfait. La disponibilité dépend d’iOS et du tunnel. Fermer ce panneau ne rétablit pas le GPS réel.")
                    .font(.footnote).foregroundStyle(.secondary)
            }.padding(25)
        }
        .buttonStyle(.borderedProminent).controlSize(.large).tint(.mint)
        .preferredColorScheme(.dark).interactiveDismissDisabled(busy)
        .onReceive(NotificationCenter.default.publisher(for: .ghstxDeviceFailure)) { note in
            if phase == .connecting, let reason = note.object as? String { fail(reason) }
        }
        .onReceive(clock) { _ in tick() }
    }
    private func fail(_ reason:String) {
        token = UUID()
        message = reason
        phase = .failed
    }
    private func prepared(direct:Bool = false) -> Bool {
        guard FileManager.default.fileExists(atPath:PairingFileStore.url.path) else {
            fail("Importe ton jumelage dans Connexion GPS."); return false
        }
        guard direct || filesReady || ddi.coolisMounted || LocationSimulationSession.isOpen else {
            fail("Les fichiers de développement ne sont pas encore prêts. Laisse GHSTX ouvert avec Internet puis réessaie."); return false
        }
        return true
    }
    private func begin(_ withoutRadio:Bool, direct:Bool = false) {
        guard phase == .ready || phase == .offline else { return }
        guard prepared(direct:direct), (withoutRadio ? disconnected : mobileOnly) else { return }
        directOnly = direct
        offline = withoutRadio
        if direct { send(); return }
        if LocationSimulationSession.isOpen || ddi.coolisMounted { send(); return }
        phase = .connecting
        deadline = Date().addingTimeInterval(45)
        if !tunnel.isConnected { startTunnelAfterPendingLocationCommands(showErrorUI:false) }
        else if ddi.mountingThread == nil { ddi.pubMount() }
    }
    private func tick() {

        if busy && Date() > deadline {
            fail(phase == .connecting ? "Connexion ou montage impossible. Vérifie le tunnel et les fichiers de développement." : "Délai dépassé. L’état du point reste inconnu.")
            return
        }
        guard UIApplication.shared.applicationState == .active else { return }
        if phase == .connecting && (ddi.coolisMounted || LocationSimulationSession.isOpen) {
            guard (offline ? disconnected : mobileOnly) else { fail("Le réseau a changé pendant la préparation."); return }
            send()
        } else if phase == .restore {
            guard mobileOnly else { stableSince = nil; return }
            if let since = stableSince {
                if Date().timeIntervalSince(since) >= 3 { verify() }
            } else { stableSince = Date() }
        }
    }
    private func send() {
        guard !sent else { return }
        sent = true
        phase = .applying
        deadline = Date().addingTimeInterval(40)
        let id = token
        UserDefaults.standard.removeObject(forKey:"ghstx.lastMobileError")
        let ticket = GHSTXCommand(point) { ok in
            if ok { accepted() }
            guard token == id else { return }
            guard ok else {
                let detail = UserDefaults.standard.string(forKey:"ghstx.lastMobileError") ?? "Commande indisponible."
                let hint = detail.contains("code 3") ? " La connexion au service de jumelage a échoué." : (directOnly ? " Le DDI doit déjà être chargé pour l’essai direct." : "")
                fail(detail + hint)
                return
            }
            if mobileOnly && !offline { verify() } else { phase = .restore }
        }
        NotificationCenter.default.post(name:GHSTXCommand.channel,object:ticket)
        if !ticket.received { ticket.finish(false) }
    }
    private func verify() {
        phase = .checking
        deadline = Date().addingTimeInterval(25)
        let id = token
        let p = point
        LocationSimulationCommandQueue.shared.async {
            let ok = ghstxCheckOpenSession(p.latitude,p.longitude)
            DispatchQueue.main.async {
                guard token == id else { return }
                guard ok && mobileOnly else { fail("La session mobile n’a pas pu être confirmée."); return }
                phase = .done
            }
        }
    }
}

// Inspect once, then release the monitor. A later change must not start a competing
// handshake while the user is applying a point.
func ghstxStartOnWiFi() {
    let monitor = NWPathMonitor(requiredInterfaceType: .wifi)
    monitor.pathUpdateHandler = { path in
        monitor.pathUpdateHandler = nil
        monitor.cancel()
        guard path.status == .satisfied, !LocationSimulationSession.isOpen,
              !LocationSimulationSession.isMaintained else { return }
        startTunnelInBackground(showErrorUI:false)
    }
    monitor.start(queue:.main)
}
