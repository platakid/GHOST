"""Build GHSTX from the verified upstream source tree. AGPL-3.0-only."""
from pathlib import Path
import sys,hashlib,plistlib,shutil
BASE=Path(__file__).resolve().parent
root=Path(sys.argv[1]).resolve()
src=root/'TLocation'
def fingerprint(folder):
    h=hashlib.sha256()
    for file in sorted((p for p in folder.rglob('*') if p.is_file() and '.git' not in p.relative_to(folder).parts),key=lambda p:p.relative_to(folder).as_posix()):
        if file.is_symlink(): raise ValueError('Unexpected link')
        h.update(file.relative_to(folder).as_posix().encode()+b'\0')
        h.update(hashlib.sha256(file.read_bytes()).digest())
    return h.hexdigest()
digest=fingerprint(root)
if digest!='93966c8bcec2ded421dc26ce4778a493cd49d1bc2a2cb6832ec392dda24c3f3f':raise RuntimeError('Unexpected upstream files: '+digest)
def edit(path,changes):
    txt=path.read_text()
    for old,new in changes:
        if txt.count(old)!=1:raise RuntimeError('Source shape changed: '+str(path)+' '+old[:60])
        txt=txt.replace(old,new)
    path.write_text('// GHSTX modification, 2026-12-11. AGPL-3.0-only. See NOTICE.md.\n'+txt)
# Keep the upstream session view mounted, including the location lifecycle.
# A single SwiftUI window owns both the device services and the GHSTX interface.
edit(src/'Views/RootView.swift',[
('struct RootView: View {','''struct RootView: View {
    @State private var showEngineSetup = false'''),
('        .sheet(isPresented: $isShowingSettings) {','''        .overlay {
            ZStack(alignment: .topTrailing) {
                GHSTXScreen(ready: isReady, configure: {
                    if isReady { isShowingSettings = true }
                    else { showEngineSetup = true }
                })
                .ignoresSafeArea()
                .opacity(showEngineSetup ? 0 : 1)
                .allowsHitTesting(!showEngineSetup)
                .accessibilityHidden(showEngineSetup)
                if showEngineSetup {
                    Button(action: {showEngineSetup = false}) {
                        Label("GHSTX",systemImage:"chevron.left")
                            .font(.subheadline.bold())
                            .padding(.horizontal,14).padding(.vertical,10)
                            .background(Color.black,in:Capsule()).foregroundStyle(.white)
                    }.padding(.trailing,16).padding(.top,4)
                }
            }
        }
        .onChange(of: isReady) { _, ready in
            if ready {showEngineSetup = false}
        }
        .sheet(isPresented: $isShowingSettings) {'''),
('        .onOpenURL { url in\n            handleURL(url)\n        }','')])
# Native requests stay inside this process. Return success only from the
# existing device operation's completion, never on notification delivery.
anchor='        .onReceive(NotificationCenter.default.publisher(for: .simulateLocationRequested))'
edit(src/'Views/MapSelectionView.swift',[
(anchor,'''        .onReceive(NotificationCenter.default.publisher(for: GHSTXCommand.channel)) { notification in
            guard let command = notification.object as? GHSTXCommand, command.isAwaitingAcceptance else {return}
            guard pairingExists else {
                if command.claim() { command.finish(false, reason: "Jumelage introuvable par le moteur. Importe le fichier dans Connexion GPS.") }
                return
            }
            guard !isBusy, !isReturningToRealLocation else {
                command.waitingReason = "Le moteur termine une autre commande. Attends quelques secondes puis réessaie."
                return
            }
            if let point = command.point {
                guard usable(point) else {
                    if command.claim() { command.finish(false, reason: "Coordonnées invalides.") }
                    return
                }
                guard command.claim() else {return}
                simulate(at:point, ghstxResult:{command.finish($0, reason:$1)})
            } else {
                guard command.claim() else {return}
                clear(onFailure:{command.finish(false, reason: UserDefaults.standard.string(forKey:"ghstx.lastMobileError"))},onCleared:{command.finish(true)})
            }
        }
'''+anchor),
('private func simulate(at target: CLLocationCoordinate2D?) {','private func simulate(at target: CLLocationCoordinate2D?, ghstxResult: ((Bool, String?)->Void)? = nil) {'),
('        guard pairingExists, let coord = target, !isBusy else { return }','''        guard pairingExists, let coord = target, !isBusy else {
            ghstxResult?(false, "Le moteur a refusé la commande avant le GPS : jumelage, coordonnées ou opération en cours.")
            return
        }'''),
('operation: { locationUpdateCode(for: coord) }','operation: { locationUpdateCode(for: coord) },\n            onFailure: {ghstxResult?(false, UserDefaults.standard.string(forKey:"ghstx.lastMobileError"))}'),
('            BackgroundLocationManager.shared.requestStart()','            BackgroundLocationManager.shared.requestStart()\n            ghstxResult?(true, nil)')])
edit(src/'Views/SettingsView.swift',[('                SigningRenewSection()','                // Signing is handled outside GHSTX.')])
shutil.copyfile(BASE/'Ghost.swift',src/'GHSTXStudio.swift')
shutil.copyfile(BASE/'NOTICE.md',root/'NOTICE.md')
shutil.copyfile(root/'LICENSE',src/'GHSTX-License.txt')
info=src/'Info.plist'
d=plistlib.loads(info.read_bytes())
d.pop('CFBundleURLTypes',None)
d['CFBundleDisplayName']='GHSTX'
d['CFBundleName']='GHSTX'
info.write_bytes(plistlib.dumps(d))
project=root/'TLocation.xcodeproj/project.pbxproj'
text=project.read_text()
assert 'PBXFileSystemSynchronizedRootGroup' in text
text=text.replace('INFOPLIST_KEY_CFBundleDisplayName = TLocation;', 'INFOPLIST_KEY_CFBundleDisplayName = GHSTX;')
text=text.replace('PRODUCT_BUNDLE_IDENTIFIER = vn.truongkma.tlocation;', 'PRODUCT_BUNDLE_IDENTIFIER = ca.ghost.routestudio;')
text=text.replace('SWIFT_VERSION = 5.0;', 'SWIFT_VERSION = 5.0;\n\t\t\t\tOTHER_SWIFT_FLAGS = "$(inherited) -D GHSTX_DEVICE -D GHSTX_CELL -D TLOCATION_LOGS";')
project.write_text(text)


# Direct local routing is provided by Clash Mi, not an embedded proxy.
p=src/'Views/RootView.swift'
s=p.read_text().replace("https://apps.apple.com/us/app/localdevvpn/id6755608044","https://apps.apple.com/app/clash-mi/id6744321968")
s=s.replace('        URL(string: "stosvpn://")!,\n','')
s=s.replace('Open LocalDevVPN and connect the VPN, and make sure Wi-Fi is joined to a network.', 'Active le profil GHSTX dans Clash Mi. Pour les données mobiles, utilise le menu GHSTX.').replace('Open LocalDevVPN", systemImage:', 'Installer Clash Mi", systemImage:')
p.write_text(s)
# Keep the display name consistent in localized InfoPlist entries.
import json
loc=src/'InfoPlist.xcstrings'
data=json.loads(loc.read_text())
data['strings'].pop('CFBundleDisplayName',None)
loc.write_text(json.dumps(data,ensure_ascii=False,indent=2))


# Native-only dependencies are typechecked by the actual iPhone build.
shutil.copyfile(BASE/'MobileStart.swift',src/'MobileStart.swift')
edit(src/'Views/RootView.swift',[('            startTunnelInBackground()','            startTunnelInBackground(showErrorUI: false)')])
bridge=src/'Device/IdeviceFFIBridge.swift'
with bridge.open('a',encoding='utf8') as f:
    f.write("""

// Mobile maintenance must never create a new tunnel after the radio transition.
// The existing MapSelectionView resend loop owns the serial queue.
func ghstxResendOpenSession(_ lat: Double, _ lon: Double) -> Int32 {
    dispatchPrecondition(condition: .onQueue(LocationSimulationCommandQueue.shared))
    guard let handle = LocationSimulationState.locationSimulation else { return 10 }
    if let error = location_simulation_set(handle, lat, lon) {
        idevice_error_free(error)
        LocationSimulationState.cleanup()
        return 11
    }
    return 0
}
""")
edit(src/'Views/MapSelectionView.swift',[
('            guard let simulatedCoordinate else { return }', '''            guard let simulatedCoordinate else { return }
            guard !GHSTXMobileMaintenance.state.held else { return }'''),
('                let code = locationUpdateCode(for: sendCoordinate)', '''                let mobile = GHSTXMobileMaintenance.state
                guard !mobile.held else { return }
                let code = mobile.enabled
                    ? ghstxResendOpenSession(sendCoordinate.latitude, sendCoordinate.longitude)
                    : locationUpdateCode(for: sendCoordinate)
                if mobile.enabled {
                    DispatchQueue.main.async {
                        NotificationCenter.default.post(name: .ghstxMobileResend, object: code)
                    }
                }'''),
('            currentLocationProvider.refreshTracking()\n            onCleared?()', '''            currentLocationProvider.refreshTracking()
            GHSTXMobileMaintenance.set(enabled: false, held: false)
            onCleared?()''')])
edit(src/'Views/MapSelectionView.swift',[("                    onFailure?()\n                    pendingAlert = .message(title: errorTitle", """                    let steps: [Int32:String] = [1:"Adresse",2:"Jumelage",3:"Tunnel",9:"Serveur de développement",10:"Service de localisation",11:"Application du point",12:"Retour GPS"]
                    let step = steps[code] ?? "Commande"
                    let hint = code == 3 ? " · Vérifie que Clash Mi reste connecté après la coupure des données." : ""
                    let reason = step + " · code " + String(code) + hint
                    UserDefaults.standard.set(reason,forKey:"ghstx.lastMobileError")
                    let guidedMobile = GHSTXMobileMaintenance.state.held
                    onFailure?()
                    if guidedMobile { return }
                    pendingAlert = .message(title: errorTitle""")])

# 0.5.1: serialize mount attempts, distinguish an unreachable service from an absent image.
def only(name):
    f, = src.rglob(name)
    return f
edit(src/'App/TLocationApp.swift',[('            MountingProgress.shared.pubMount()', '''            await MainActor.run {
                if TunnelManager.shared.isConnected { MountingProgress.shared.pubMount() }
            }''')])
rootView=src/'Views/RootView.swift'
edit(rootView,[('            startTunnelInBackground(showErrorUI: false)\n            MountingProgress.shared.checkforMounted()', '            startTunnelInBackground(showErrorUI: false)'),
('''            if mounting.mountingThread == nil, !mounting.coolisMounted {
                MountingProgress.shared.checkforMounted()
            }''','            // DDI readiness is evaluated after tunnel startup and file download.'),
('        startTunnelAfterPendingLocationCommands()\n        MountingProgress.shared.checkforMounted()', '        startTunnelAfterPendingLocationCommands()')])
edit(only('TunnelManager.swift'),[('            isConnected = false\n            handleStartFailure', '''            isConnected = false
            NotificationCenter.default.post(name: .ghstxDeviceFailure, object: "Tunnel · code " + String(error.code) + " : " + error.localizedDescription)
            handleStartFailure''')])
mount=only('MountingProgress.swift')
original=mount.read_text()
old=original[original.index('    func pubMount()'):original.index('            LogManager.shared.addInfoLog("DDI mount started")')]
edit(mount,[(old,'''    func pubMount() {
        DispatchQueue.main.async { self.mount() }
    }

    private func mount() {
        guard TunnelManager.shared.isConnected, mountingThread == nil, !coolisMounted else { return }
        guard ["Image.dmg", "Image.dmg.trustcache", "BuildManifest.plist"].allSatisfy({ name in
            FileManager.default.fileExists(atPath: URL.documentsDirectory.appendingPathComponent("DDI/"+name).path)
        }) else { return }
        let thread = Thread { [weak self] in
            guard let self else { return }
            switch checkMountStatus() {
            case .mounted:
                DispatchQueue.main.async {
                    self.coolisMounted = true
                    self.mountingThread = nil
                }
                return
            case .unreachable:
                DispatchQueue.main.async {
                    self.mountingThread = nil
                    markTunnelDisconnected()
                    let msg = "Service de montage inaccessible. Vérifie le tunnel dans Connexion GPS."
                    LogManager.shared.addErrorLog(msg)
                    NotificationCenter.default.post(name: .ghstxDeviceFailure, object: msg)
                }
                return
            case .notMounted:
                break
            }
'''),('''                    showAlert(title: String(localized: "DDI Mount Failed"), message: mountError, showOk: true, showTryAgain: true) { shouldTryAgain in
                        if shouldTryAgain {
                            self.mount()
                        }
                    }''','''                    markTunnelDisconnected()
                    let msg = "DDI : " + mountError
                    NotificationCenter.default.post(name: .ghstxDeviceFailure, object: msg)
                    LogManager.shared.addErrorLog(msg)'''),
('                    self.checkforMounted()','                    // Mount succeeded. Avoid a competing second connection.')])
edit(rootView,[('    @State private var showEngineSetup = false','''    @State private var showEngineSetup = false
    @State private var connectionIssue: String?'''),('        .onChange(of: isReady) { _, ready in','''        .onReceive(NotificationCenter.default.publisher(for: .ghstxDeviceFailure)) { note in
            connectionIssue = note.object as? String
        }
        .onChange(of: isReady) { _, ready in
            if ready { connectionIssue = nil }'''),('                if !tunnel.isConnected {','''                if let connectionIssue {
                    Text(connectionIssue).font(.footnote).foregroundStyle(.orange).lineLimit(4)
                }
                if !tunnel.isConnected {'''),('    private func retryConnection() {','    private func retryConnection() {\n        connectionIssue = nil')])

# Automatic pairing only on an associated Wi-Fi path. Mobile starts are explicit.
edit(rootView,[('            startTunnelInBackground(showErrorUI: false)','            ghstxStartOnWiFi()'), ('                startTunnelAfterPendingLocationCommands()\n                AlertPresenter.dismissPresentedAlert()', '                ghstxStartOnWiFi()\n                AlertPresenter.dismissPresentedAlert()')])
edit(src/'App/TLocationApp.swift',[('                startTunnelInBackground(showErrorUI: false)','                ghstxStartOnWiFi()')])

# The two connection modes use the same local profile.
p=only('TunnelManager.swift')
s=p.read_text().replace('LocalDevVPN', 'Clash Mi')
s=s.replace('Confirm Wi-Fi and Clash Mi are both connected.', 'Confirm the GHSTX profile in Clash Mi; use the mobile guide if Wi-Fi is off.')
s=s.replace('Confirm Wi-Fi and Clash Mi are connected.', 'Confirm the GHSTX profile in Clash Mi; use the mobile guide if Wi-Fi is off.')
p.write_text(s)

# Route manual setup retries through the Wi-Fi-only gate; cellular uses the wizard.
edit(rootView,[('''        connectionIssue = nil
        markTunnelDisconnected()
        startTunnelAfterPendingLocationCommands()''', '''        connectionIssue = nil
        ghstxRetryOnWiFi {
            connectionIssue = "Sur données mobiles, utilise le guide du menu GHSTX. Si une session est déjà active, rétablis le GPS réel avant de reconnecter."
        }''')])
