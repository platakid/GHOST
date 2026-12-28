// SPDX-License-Identifier: AGPL-3.0-only
// GHSTX 0.5.4, modified 2026-12-11. See NOTICE.md.
import UIKit
import MapKit
import CoreLocation
import UniformTypeIdentifiers
import Foundation

typealias Point = CLLocationCoordinate2D

func usable(_ p: Point) -> Bool {
    p.latitude.isFinite && p.longitude.isFinite && abs(p.latitude) <= 85.051128 && abs(p.longitude) <= 180
}

#if !GHSTX_DEVICE
@main
final class GHSTXApp: UIResponder, UIApplicationDelegate {}

@objc(GHSTXSceneDelegate)
final class GHSTXSceneDelegate: UIResponder, UIWindowSceneDelegate {
    var window: UIWindow?
    func scene(_ scene: UIScene, willConnectTo session: UISceneSession, options connectionOptions: UIScene.ConnectionOptions) {
        guard let ws = scene as? UIWindowScene else {return}
        let w = UIWindow(windowScene:ws)
        w.rootViewController = Studio()
        window = w
        w.makeKeyAndVisible()
    }
    func sceneWillResignActive(_ scene: UIScene) {
        (window?.rootViewController as? Studio)?.suspend()
    }
    func sceneDidDisconnect(_ scene: UIScene) {
        (window?.rootViewController as? Studio)?.suspend()
        window = nil
    }
}

#endif

struct Trip: Codable {
    var name: String
    var pairs: [[Double]]
    init(_ name: String, _ points: [Point]) {
        self.name = name
        pairs = points.map { [$0.latitude, $0.longitude] }
    }
    var points: [Point] {
        pairs.compactMap { v -> Point? in
            guard v.count == 2 else { return nil }
            let p = Point(latitude: v[0], longitude: v[1])
            return usable(p) ? p : nil
        }
    }
}

final class GPXReader: NSObject, XMLParserDelegate {
    var points: [Point] = []
    var failed = false
    func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?, qualifiedName: String?, attributes a: [String:String]) {
        guard ["trkpt","rtept","wpt"].contains(elementName) else { return }
        guard points.count < 5000, let lat = Double(a["lat"] ?? ""), let lon = Double(a["lon"] ?? ""), lat.isFinite, lon.isFinite, abs(lat) <= 85.051128, abs(lon) <= 180 else {
            failed = true
            parser.abortParsing()
            return
        }
        points.append(Point(latitude: lat, longitude: lon))
    }
}

final class Studio: UIViewController, MKMapViewDelegate, UISearchBarDelegate, UIDocumentPickerDelegate, CLLocationManagerDelegate, UIGestureRecognizerDelegate {
    private let boost = UISegmentedControl(items:["1×","5×","20×"])
    private let velocity = UILabel()
    private let multipliers:[Double] = [1,5,20]
    private var manualMps:Double {
        let i = boost.selectedSegmentIndex
        return speedMps * (multipliers.indices.contains(i) ? multipliers[i] : 1)
    }
    @objc private func setBoost(){
        defaults.set(boost.selectedSegmentIndex,forKey:"stick-speed")
        refreshVelocity()
        UISelectionFeedbackGenerator().selectionChanged()
        pop(velocity)
    }
    @objc private func refreshVelocity(){
        let kmh = Int((manualMps*3.6).rounded())
        velocity.text = "Joystick · max. \(kmh) km/h"
        velocity.textColor = boost.selectedSegmentIndex > 0 ? accent : .secondaryLabel
        boost.accessibilityValue = "Maximum \(kmh) kilomètres par heure"
    }
    private func manualStep(_ p:Point,vector:CGPoint,dt:Double) -> Point {
        let d = manualMps * min(max(dt,0),0.25)
        let lat = min(85.051128,max(-85.051128,p.latitude-Double(vector.y)*d/111195))
        let lon = p.longitude+Double(vector.x)*d/(111195*cos(lat*Double.pi/180))
        return Point(latitude:lat,longitude:(lon+540).truncatingRemainder(dividingBy:360)-180)
    }
    private let mode = UILabel()
    private let fold = UIButton(type:.system)
    private let transport = UIStackView()
    private var collapsed = false
    private var lastPlaying: Bool?
    private var lastCount = -1
    private var reveal: Timer?
    private var motion: Bool { !UIAccessibility.isReduceMotionEnabled }
    private let recall = UIButton(type:.system)
    private var selected:Point?
    private let holdKey = "ghstx.last.request.v1"
    private var remembered:Point? {
        guard let r = defaults.array(forKey:holdKey) as? [Double],r.count == 3 else {return nil}
        let p = Point(latitude:r[0],longitude:r[1])
        return usable(p) ? p : nil
    }
    private func record(_ p:Point){
        defaults.set([p.latitude,p.longitude,Date().timeIntervalSince1970],forKey:holdKey)
        defaults.removeObject(forKey:"ghstx.stop.requested")
        refreshRecall()
    }
    private func refreshRecall(){
        guard let r = defaults.array(forKey:holdKey) as? [Double],r.count == 3,remembered != nil else {
            recall.isHidden = true
            return
        }
        let stop = defaults.bool(forKey:"ghstx.stop.requested")
        let date = DateFormatter.localizedString(from:Date(timeIntervalSince1970:r[2]),dateStyle:.short,timeStyle:.short)
        recall.isHidden = collapsed
        recall.setTitle(stop ? "Arrêt demandé · vérifier ou réessayer ›" : "Dernier envoi · "+date+"   ↗",for:.normal)
    }
    private func restorePoint(){
        guard let p = remembered else {return}
        let a = menuSheet("Dernier point transmis",format(p)+"\nAucune expiration programmée. L’état du GPS est inconnu. Si iOS interrompt la simulation, vérifie la connexion puis renvoie le point.")
        item(a,"Replacer le repère"){self.focus(p)}
        item(a,"Renvoyer le même point"){self.confirmSend(p)}
        item(a,"Demander le retour au GPS réel"){self.confirmSend(nil)}
        item(a,"Oublier ce point sans modifier le GPS"){
            self.defaults.removeObject(forKey:self.holdKey)
            self.defaults.removeObject(forKey:"ghstx.stop.requested")
            self.refreshRecall()
            self.showStatus("Historique effacé sur cet appareil.")
        }
        present(a,animated:true)
    }
    private let sendButton = UIButton(type:.custom)
    private let clearButton = UIButton(type:.custom)
    private let addButton = UIButton(type:.custom)
    private let status = UILabel()
    private let speedPanel = UIView()
    private let accent = UIColor(red:0.23,green:0.86,blue:0.68,alpha:1)
    private let surface = UIColor(white:0.105,alpha:1)
    private let raised = UIColor(white:0.18,alpha:1)
    private var queued = false
    private var target:Point? { selected ?? (gps.isEmpty ? nil : current) }

    private func style(_ v:UIView,radius:CGFloat){
        v.backgroundColor = surface
        v.layer.cornerCurve = .continuous
        v.layer.cornerRadius = radius
        v.layer.borderWidth = 0.7
        v.layer.borderColor = UIColor.white.withAlphaComponent(0.14).cgColor
        v.layer.shadowColor = UIColor.black.cgColor
        v.layer.shadowOpacity = 0.26
        v.layer.shadowRadius = 12
        v.layer.shadowOffset = CGSize(width:0,height:4)
    }
    private func actionButton(_ b:UIButton,_ title:String,_ image:String,primary:Bool = false,handler:@escaping ()->Void) {
        b.setTitle("  "+title,for:.normal)
        b.setImage(UIImage(systemName:image,withConfiguration:UIImage.SymbolConfiguration(pointSize:14,weight:.semibold)),for:.normal)
        b.titleLabel?.font = .systemFont(ofSize:14,weight:.semibold)
        b.titleLabel?.adjustsFontSizeToFitWidth = true
        b.titleLabel?.minimumScaleFactor = 0.69
        b.setTitleColor(primary ? .black:.white,for:.normal)
        b.tintColor = primary ? .black:.white
        b.backgroundColor = primary ? .white:raised
        b.layer.cornerRadius = 22
        b.heightAnchor.constraint(equalToConstant:44).isActive = true
        b.addAction(UIAction { [weak self,weak b] _ in
            if let b = b {self?.pop(b)}
            handler()
        },for:.touchUpInside)
    }
    private func showStatus(_ message:String) {
        if collapsed {changePanel()}
        status.text = message
        if motion {
            status.alpha = 0.2
            UIView.animate(withDuration:0.25){self.status.alpha = 1}
        }
    }
    #if GHSTX_CELL
    private var openSession:Bool { LocationSimulationSession.isOpen }
    private func mobileStart(){
        guard !queued, presentedViewController == nil else {return}
        guard let p = target, usable(p) else {alert("Maintiens un point sur la carte avant de démarrer.");return}
        pause()
        let panel = UIHostingController(rootView:MobileStart(point:p,accepted:{ [weak self] in self?.record(p) }))
        panel.sheetPresentationController?.prefersGrabberVisible = true
        present(panel,animated:true)
    }
    #else
    private var openSession:Bool { false }
    #endif
    var engineReady = false
    var configureEngine: (()->Void)?
    private func setup(){
        pause()
        if let configureEngine = configureEngine {configureEngine()}
        else {alert("Le jumelage matériel nécessite la version iPhone.")}
    }
    private func confirmSend(_ p:Point?){
        guard !queued, presentedViewController == nil else {return}
        pause()
        if let p = p, !usable(p) {alert("Position invalide.");return}
        if !engineReady && !openSession && p != nil {
            let a = UIAlertController(title:"Connecter cet iPhone",message:"La simulation nécessite un jumelage, le mode développeur, le profil local GHSTX dans Clash Mi. Ne partage jamais ton fichier de jumelage.",preferredStyle:.alert)
            a.addAction(UIAlertAction(title:"Annuler",style:.cancel))
            #if GHSTX_CELL
            a.addAction(UIAlertAction(title:"4G / 5G / LTE",style:.default){ [weak self] _ in
                DispatchQueue.main.asyncAfter(deadline:.now()+0.4){ self?.mobileStart() }
            })
            #endif
            a.addAction(UIAlertAction(title:"Configurer",style:.default){ [weak self] _ in self?.setup() })
            present(a,animated:true)
            return
        }
        let msg = p.map {format($0)+"\nCe point fixe peut modifier la position reçue par les autres apps. Contrôle le résultat dans Plans."} ?? "Vérifie ensuite la position fournie par iOS."
        let a = UIAlertController(title:p == nil ? "Rétablir le GPS réel ?":"Appliquer à cet iPhone ?",message:msg,preferredStyle:.alert)
        a.addAction(UIAlertAction(title:"Annuler",style:.cancel))
        a.addAction(UIAlertAction(title:"Confirmer",style:.default){[weak self] _ in self?.applyPoint(p)})
        present(a,animated:true)
    }
    private var requestID:UUID?
    private func applyPoint(_ p:Point?){
        guard (engineReady || openSession || p == nil),!queued else {showStatus("Moteur indisponible · vérifie le jumelage");return}
        let key = UUID()
        requestID = key
        queued = true
        showStatus("Commande en cours…")
        let ticket = GHSTXCommand(p){[weak self] ok, reason in
            guard let self = self, self.requestID == key else {return}
            self.queued = false
            self.requestID = nil
            guard ok else {self.showStatus(reason ?? "Commande refusée · vérifie la connexion");return}
            if let p = p {
                self.record(p)
                self.showStatus("Point accepté par le moteur · vérifie dans Plans")
            } else {
                self.defaults.removeObject(forKey:self.holdKey)
                self.defaults.removeObject(forKey:"ghstx.stop.requested")
                self.refreshRecall()
                self.showStatus("Arrêt confirmé par le moteur · vérifie dans Plans")
            }
        }
        ticket.submit()
        DispatchQueue.main.asyncAfter(deadline:.now()+30){[weak self] in
            guard let self = self,self.requestID == key else {return}
            self.requestID = nil
            self.queued = false
            self.showStatus("Délai dépassé · état inconnu, vérifie dans Plans")
        }
    }

    private func deselect(){
        selected = nil
        pendingPin = nil
        update()
    }
    private func addStop(){
        guard let p = selected else {return}
        guard gps.count < 5000 else {alert("Limite de 5 000 étapes.");return}
        replace(gps+[p])
        showStatus("Étape ajoutée au trajet local.")
    }

    private let checker = CLLocationManager()
    private var awaiting = false
    private var wantsCenter = false
    private var centerTicket = UUID()
    private let iosPin = MKPointAnnotation()
    private func verifyLocation(recenter:Bool = false){
        if recenter {
            pause()
            search.resignFirstResponder()
            showStatus("Recherche de la position iOS…")
        }
        if awaiting {wantsCenter = wantsCenter || recenter;return}
        wantsCenter = recenter
        centerTicket = UUID()
        let ticket = centerTicket
        DispatchQueue.main.asyncAfter(deadline:.now()+20){ [weak self] in
            guard let self = self, self.awaiting, self.centerTicket == ticket else {return}
            self.awaiting = false
            self.showStatus("Position indisponible · vérifie les autorisations")
        }
        checker.delegate = self
        checker.desiredAccuracy = kCLLocationAccuracyBest
        awaiting = true
        switch checker.authorizationStatus {
        case .notDetermined: checker.requestWhenInUseAuthorization()
        case .authorizedWhenInUse,.authorizedAlways: checker.requestLocation()
        default: awaiting = false; showStatus("Position indisponible · autorise GHSTX dans Réglages.")
        }
    }
    func locationManagerDidChangeAuthorization(_ manager:CLLocationManager){
        guard awaiting else {return}
        switch manager.authorizationStatus {
        case .authorizedWhenInUse,.authorizedAlways: manager.requestLocation()
        case .notDetermined:break
        default: awaiting = false;showStatus("Lecture de position non autorisée.")
        }
    }
    func locationManager(_ manager:CLLocationManager,didFailWithError error:Error){
        awaiting = false
        showStatus("Mesure iOS indisponible · réessayer plus tard")
    }
    func locationManager(_ manager:CLLocationManager,didUpdateLocations locations:[CLLocation]){
        guard awaiting else {return}
        awaiting = false
        guard let fix = locations.last,CLLocationCoordinate2DIsValid(fix.coordinate),fix.horizontalAccuracy >= 0,abs(fix.timestamp.timeIntervalSinceNow) < 30 else {
            showStatus("Pas de mesure iOS récente · réessaie.")
            return
        }
        if wantsCenter {
            wantsCenter = false
            recenter(on:fix)
            return
        }
        var message = "Position reçue par GHSTX\n"+format(fix.coordinate)+String(format:"\nPrécision annoncée ± %.0f m",fix.horizontalAccuracy)
        if let p = remembered {
            let distance = fix.distance(from:CLLocation(latitude:p.latitude,longitude:p.longitude))
            message += String(format:"\nÉcart au dernier point demandé %.0f m",distance)
        }
        message += "\n\nCette mesure ne confirme pas la position affichée dans les autres apps."
        if presentedViewController == nil {alert(message)} else {showStatus("Mesure iOS · "+format(fix.coordinate))}
    }


    private func recenter(on fix:CLLocation){
        guard usable(fix.coordinate) else {showStatus("Hors de la carte");return}
        map.removeAnnotation(iosPin)
        iosPin.title = "Position iOS"
        iosPin.coordinate = fix.coordinate
        map.addAnnotation(iosPin)
        let span = min(18000.0,max(650.0,fix.horizontalAccuracy*5.0))
        map.setRegion(MKCoordinateRegion(center:fix.coordinate,latitudinalMeters:span,longitudinalMeters:span),animated:motion)
        showStatus("Position iOS · "+format(fix.coordinate))
    }
    private func enter(){
        guard motion else { return }
        let parts = [panel as UIView,pad]
        for (i,v) in parts.enumerated(){
            v.transform = CGAffineTransform(translationX:0,y:32).scaledBy(x:0.92,y:0.92)
            v.alpha = 0
            UIView.animate(withDuration:0.72,delay:Double(i)*0.09,usingSpringWithDamping:0.81,initialSpringVelocity:0.35,options:[.allowUserInteraction,.beginFromCurrentState],animations:{
                v.transform = .identity
                v.alpha = 1
            },completion:nil)
        }
    }
    private func pop(_ v:UIView){
        guard motion else {return}
        v.transform = CGAffineTransform(scaleX:0.78,y:0.78)
        UIView.animate(withDuration:0.49,delay:0,usingSpringWithDamping:0.55,initialSpringVelocity:0.65,options:[.allowUserInteraction,.beginFromCurrentState],animations:{ v.transform = .identity },completion:nil)
    }
    private func ripple(at point:Point){
        let c = map.convert(point,toPointTo:map)
        guard motion, c.x.isFinite, c.y.isFinite, map.bounds.contains(c) else {return}
        for index in 0...1 {
            let ring = UIView(frame:CGRect(x:0,y:0,width:32,height:32))
            ring.center = c
            ring.isUserInteractionEnabled = false
            ring.layer.borderWidth = 1.6
            ring.layer.cornerRadius = 16
            ring.layer.borderColor = accent.cgColor
            ring.backgroundColor = UIColor.systemCyan.withAlphaComponent(0.16)
            ring.alpha = 0.9
            map.addSubview(ring)
            UIView.animate(withDuration:0.75,delay:0.13*Double(index),options:[.curveEaseOut,.allowUserInteraction],animations:{
                ring.transform = CGAffineTransform(scaleX:3.6,y:3.6)
                ring.alpha = 0
            },completion:{_ in ring.removeFromSuperview()})
        }
    }
    @objc private func changePanel(){
        collapsed.toggle()
        UISelectionFeedbackGenerator().selectionChanged()
        fold.accessibilityLabel = collapsed ? "Développer la fiche":"Réduire la fiche"
        let changes = {
            self.transport.isHidden = self.collapsed || self.total == 0
            self.pad.isHidden = self.collapsed
            self.speedPanel.isHidden = self.collapsed
            self.info.isHidden = self.collapsed
            self.status.isHidden = self.collapsed
            self.recall.isHidden = self.collapsed || self.remembered == nil
            self.slider.isHidden = self.collapsed || self.total == 0
            self.fold.transform = CGAffineTransform(rotationAngle:self.collapsed ? .pi:0)
            self.view.layoutIfNeeded()
        }
        if motion {
            UIView.animate(withDuration:0.52,delay:0,usingSpringWithDamping:0.86,initialSpringVelocity:0.25,options:[.beginFromCurrentState,.allowUserInteraction],animations:changes,completion:nil)
        } else {changes()}
    }
    func gestureRecognizerShouldBegin(_ gestureRecognizer:UIGestureRecognizer) -> Bool {
        guard let pan = gestureRecognizer as? UIPanGestureRecognizer else {return true}
        let v = pan.velocity(in:view)
        return abs(v.y) > abs(v.x)*1.2
    }
    func gestureRecognizer(_ gestureRecognizer:UIGestureRecognizer, shouldReceive touch:UITouch) -> Bool {
        var node = touch.view
        while let v = node, v !== panel {
            if v is UISlider || v is UISegmentedControl {return false}
            node = v.superview
        }
        return true
    }
    @objc private func dragPanel(_ pan:UIPanGestureRecognizer){
        let delta = pan.translation(in:view).y
        let speedY = pan.velocity(in:view).y
        if pan.state == .began || pan.state == .changed {
            if !motion {return}
            let resistance:CGFloat = (collapsed ? delta < 0 : delta > 0) ? 0.65 : 0.18
            let y = min(64,max(-64,delta * resistance))
            panel.transform = CGAffineTransform(translationX:0,y:y)
            if !collapsed {
                pad.transform = panel.transform
                speedPanel.transform = panel.transform
            }
            return
        }
        let travel = delta + speedY*0.12
        if pan.state == .ended && (collapsed ? travel < -35 : travel > 35) {changePanel()}
        let reset = {
            self.panel.transform = .identity
            self.speedPanel.transform = .identity
            self.pad.transform = .identity
        }
        if motion {
            UIView.animate(withDuration:0.42,delay:0,usingSpringWithDamping:0.84,initialSpringVelocity:0.2,options:[.beginFromCurrentState,.allowUserInteraction],animations:reset,completion:nil)
        } else {reset()}
    }
    func mapView(_ mapView:MKMapView,viewFor annotation:MKAnnotation)->MKAnnotationView? {
        guard let pin = annotation as? MKPointAnnotation else {return nil}
        let id = "location"
        let v = (mapView.dequeueReusableAnnotationView(withIdentifier:id) as? MKMarkerAnnotationView) ?? MKMarkerAnnotationView(annotation:pin,reuseIdentifier:id)
        v.annotation = pin
        if pin === iosPin {
            v.markerTintColor = .systemBlue
            v.glyphImage = UIImage(systemName:"location.fill")
            v.titleVisibility = .visible
            v.displayPriority = .required
            v.animatesWhenAdded = motion
            return v
        }
        let cursor = pin === marker
        let finish = pin.title == "Arrivée"
        v.markerTintColor = cursor ? .systemTeal : (finish ? .systemIndigo : .systemOrange)
        v.glyphImage = UIImage(systemName:cursor ? "location.fill" : (finish ? "flag.fill":"mappin"))
        v.titleVisibility = .hidden
        v.displayPriority = cursor ? .required : .defaultHigh
        v.animatesWhenAdded = motion
        return v
    }
    private func animateLine(_ line:MKPolylineRenderer){
        reveal?.invalidate()
        guard motion, gps.count < 800 else {return}
        let start = CACurrentMediaTime()
        line.strokeEnd = 0
        reveal = Timer.scheduledTimer(withTimeInterval:1.0/45.0,repeats:true){ [weak line] timer in
            guard let line = line else {timer.invalidate();return}
            let t = min(1.0,(CACurrentMediaTime()-start)/0.82)
            line.strokeEnd = CGFloat(1.0-pow(1.0-t,3.0))
            line.setNeedsDisplay()
            if t >= 1.0 {timer.invalidate()}
        }
    }
    let map = MKMapView()
    let search = UISearchBar()
    let label = UILabel()
    let info = UILabel()
    let play = UIButton(type: .system)
    let speed = UISegmentedControl(items: ["5", "20", "50", "90", "150"])
    let slider = UISlider()
    let panel = UIView()
    let pad = UIView()
    let knob = UIView()
    let marker = MKPointAnnotation()
    var pendingPin: MKPointAnnotation? {
        didSet { if let previous = oldValue {map.removeAnnotation(previous)} }
    }
    var firstAppearance = true
    override func viewDidAppear(_ animated:Bool) {
        super.viewDidAppear(animated)
        guard firstAppearance else {return}
        pendingPin = nil
        firstAppearance = false
        enter()
        view.layoutIfNeeded()
        if let d = defaults.data(forKey:"current"),let trip = try? JSONDecoder().decode(Trip.self,from:d) {
            let ps = trip.points
            if ps.count == trip.pairs.count && ps.count <= 5000 {
                replace(ps)
                fit()
            }
        }
        #if targetEnvironment(simulator)
        if ProcessInfo.processInfo.environment["GHSTX_CHECK"] == "1" {
            DispatchQueue.main.asyncAfter(deadline:.now()+1) { [weak self] in self?.runChecks() }
        }
        #endif
    }
    let card = UIStackView()
    var gps: [Point] = []
    var lengths: [Double] = []
    var progress = 0.0
    var running = false
    var repeatRoute = false
    var steering = CGPoint.zero
    var manual: Point?
    var tickTime = CACurrentMediaTime()
    var timer: Timer?
    var request: MKLocalSearch?
    var library: [Trip] = []
    let defaults = UserDefaults.standard
    var total: Double { lengths.last ?? 0 }
    var speedMps: Double {
        let rates:[Double] = [5,20,50,90,150]
        let i = speed.selectedSegmentIndex
        return (rates.indices.contains(i) ? rates[i] : 20) / 3.6
    }
    var current: Point { manual ?? location(progress) ?? map.centerCoordinate }
    func format(_ p: Point) -> String { String(format: "%.6f, %.6f",p.latitude,p.longitude) }
    func icon(_ symbol: String, _ title: String, _ action: @escaping () -> Void) -> UIButton {
        let b = UIButton(type: .system)
        b.setImage(UIImage(systemName:symbol),for:.normal)
        b.accessibilityLabel = title
        b.addAction(UIAction { _ in action() }, for:.touchUpInside)
        b.heightAnchor.constraint(greaterThanOrEqualToConstant:44).isActive = true
        return b
    }
    func stack(_ vs: [UIView]) -> UIStackView {
        let s = UIStackView(arrangedSubviews:vs)
        s.alignment = .center
        s.spacing = 8
        return s
    }
    override func viewDidLoad() {
        super.viewDidLoad()
        map.frame = view.bounds
        map.autoresizingMask = [.flexibleWidth,.flexibleHeight]
        map.delegate = self
        map.showsCompass = false
        map.isRotateEnabled = false
        map.isPitchEnabled = false
        view.addSubview(map)
        overrideUserInterfaceStyle = .dark
        view.tintColor = .white
        map.overrideUserInterfaceStyle = .dark
        map.pointOfInterestFilter = .excludingAll
        map.showsBuildings = true
        let press = UILongPressGestureRecognizer(target:self,action:#selector(drop(_:)))
        press.minimumPressDuration = 0.48
        map.addGestureRecognizer(press)
        let title = UILabel()
        title.text = "GHSTX"
        title.font = .systemFont(ofSize:17,weight:.bold)
        title.accessibilityLabel = "GHSTX"
        title.setContentCompressionResistancePriority(.required, for:.horizontal)
        search.placeholder = "Lieu ou coordonnées"
        search.searchBarStyle = .minimal
        search.delegate = self
        search.returnKeyType = .search
        let more = icon("ellipsis","Options"){ [weak self] in self?.menu() }
        let top = UIView()
        let bar = stack([title,search,more])
        bar.spacing = 1
        top.addSubview(bar)
        search.heightAnchor.constraint(equalToConstant:48).isActive = true
        style(top,radius:26)
        style(panel,radius:25)
        search.searchTextField.font = .systemFont(ofSize:16)
        search.searchTextField.backgroundColor = .clear
        search.searchTextField.clearButtonMode = .whileEditing
        search.setContentCompressionResistancePriority(.defaultLow,for:.horizontal)
        more.widthAnchor.constraint(equalToConstant:40).isActive = true
        label.font = .monospacedDigitSystemFont(ofSize:20,weight:.semibold)
        label.minimumScaleFactor = 0.65
        label.adjustsFontSizeToFitWidth = true
        info.font = .systemFont(ofSize:13,weight:.medium)
        info.textColor = .secondaryLabel
        info.adjustsFontSizeToFitWidth = true
        info.minimumScaleFactor = 0.7
        let star = icon("bookmark","Enregistrer le trajet"){ [weak self] in self?.save() }
        let fitButton = icon("location.fill","Recentrer sur ma position iOS"){ [weak self] in self?.verifyLocation(recenter:true) }
        star.widthAnchor.constraint(equalToConstant:40).isActive = true
        fitButton.widthAnchor.constraint(equalToConstant:40).isActive = true
        mode.textColor = accent
        mode.font = .systemFont(ofSize:11,weight:.bold)
        fold.setImage(UIImage(systemName:"chevron.down"),for:.normal)
        fold.accessibilityLabel = "Réduire la fiche"
        fold.widthAnchor.constraint(equalToConstant:42).isActive = true
        fold.heightAnchor.constraint(equalToConstant:36).isActive = true
        fold.addTarget(self,action:#selector(changePanel),for:.touchUpInside)
        let verify = icon("scope","Vérifier la position iOS"){ [weak self] in self?.verifyLocation() }
        verify.widthAnchor.constraint(equalToConstant:44).isActive = true
        backStep.setImage(UIImage(systemName:"arrow.uturn.backward"),for:.normal)
        backStep.widthAnchor.constraint(equalToConstant:42).isActive = true
        backStep.heightAnchor.constraint(equalToConstant:44).isActive = true
        backStep.addAction(UIAction{[weak self] _ in self?.undoStep()},for:.touchUpInside)
        let eyebrow = stack([mode,UIView(),backStep,verify,fold])
        let drag = UIPanGestureRecognizer(target:self,action:#selector(dragPanel(_:)))
        drag.delegate = self
        drag.maximumNumberOfTouches = 1
        panel.addGestureRecognizer(drag)
        let handle = UIView()
        handle.backgroundColor = UIColor.white.withAlphaComponent(0.34)
        handle.layer.cornerRadius = 2
        handle.translatesAutoresizingMaskIntoConstraints = false
        panel.addSubview(handle)
        NSLayoutConstraint.activate([
            handle.topAnchor.constraint(equalTo:panel.topAnchor,constant:7),
            handle.centerXAnchor.constraint(equalTo:panel.centerXAnchor),
            handle.heightAnchor.constraint(equalToConstant:4),
            handle.widthAnchor.constraint(equalToConstant:38)
        ])
        let heading = stack([label,star,fitButton])
        mode.adjustsFontSizeToFitWidth = true
        mode.minimumScaleFactor = 0.7
        label.setContentCompressionResistancePriority(.defaultLow,for:.horizontal)
        label.setContentHuggingPriority(.defaultLow,for:.horizontal)
        card.axis = .vertical
        card.spacing = 3
        speed.selectedSegmentIndex = 1
        speed.setContentCompressionResistancePriority(.defaultLow,for:.horizontal)
        speed.accessibilityLabel = "Vitesse en kilomètres par heure"
        slider.addTarget(self,action:#selector(scrub),for:.valueChanged)
        slider.accessibilityLabel = "Progression du trajet"
        play.setImage(UIImage(systemName:"play.fill"),for:.normal)
        play.accessibilityLabel = "Lecture ou pause"
        play.addTarget(self,action:#selector(toggle),for:.touchUpInside)
        play.widthAnchor.constraint(equalToConstant:40).isActive = true
        let units = UILabel()
        units.text = "km/h"
        units.font = .systemFont(ofSize:12)
        units.setContentCompressionResistancePriority(.required,for:.horizontal)
        play.backgroundColor = .white
        play.tintColor = .black
        play.layer.cornerRadius = 20
        let playHeight = play.heightAnchor.constraint(equalToConstant:40)
        playHeight.priority = .defaultHigh
        playHeight.isActive = true
        transport.spacing = 8
        transport.alignment = .center
        [play,speed,units].forEach { transport.addArrangedSubview($0) }
        actionButton(sendButton,"Appliquer","arrow.up",primary:true){ [weak self] in
            guard let self = self else {return}
            if let p = self.target {self.confirmSend(p)} else {self.setup()}
        }
        actionButton(clearButton,"GPS réel","location"){ [weak self] in self?.confirmSend(nil) }
        actionButton(addButton,"Étape","plus"){ [weak self] in self?.addStop() }
        let actions = stack([sendButton,addButton,clearButton])
        actions.distribution = .fillEqually
        status.textColor = .secondaryLabel
        status.font = .systemFont(ofSize:12,weight:.medium)
        status.adjustsFontSizeToFitWidth = true
        status.minimumScaleFactor = 0.72
        status.text = "Maintiens la carte pour choisir une position"
        status.numberOfLines = 2
        status.lineBreakMode = .byWordWrapping
        recall.titleLabel?.font = .systemFont(ofSize:12,weight:.semibold)
        recall.contentHorizontalAlignment = .leading
        recall.tintColor = accent
        recall.titleLabel?.adjustsFontSizeToFitWidth = true
        recall.addAction(UIAction { [weak self] _ in self?.restorePoint() },for:.touchUpInside)
        refreshRecall()
        [eyebrow,heading,info,slider,transport,actions,recall,status].forEach { card.addArrangedSubview($0) }
        card.setCustomSpacing(12,after:transport)
        card.setCustomSpacing(8,after:actions)
        card.setCustomSpacing(8,after:info)
        card.setCustomSpacing(9,after:slider)
        panel.addSubview(card)
        pad.backgroundColor = surface
        pad.layer.cornerRadius = 38
        pad.layer.shadowOpacity = 0.16
        pad.layer.shadowRadius = 12
        pad.layer.shadowOffset = CGSize(width:0,height:4)
        pad.layer.borderWidth = 1
        pad.layer.borderColor = UIColor.white.withAlphaComponent(0.16).cgColor
        for i in 0..<12 {
            let angle = CGFloat(i) * .pi / 6
            let side:CGFloat = i % 3 == 0 ? 4:2
            let dot = UIView(frame:CGRect(x:0,y:0,width:side,height:side))
            dot.layer.cornerRadius = side/2
            dot.backgroundColor = .tertiaryLabel
            dot.center = CGPoint(x:38+30*sin(angle),y:38+30*cos(angle))
            pad.addSubview(dot)
        }
        knob.backgroundColor = accent
        knob.frame = CGRect(x:23,y:23,width:30,height:30)
        knob.layer.cornerRadius = 15
        knob.layer.shadowColor = accent.cgColor
        knob.layer.shadowOpacity = 0.45
        knob.layer.shadowRadius = 6
        knob.layer.shadowOffset = CGSize(width:0,height:2)
        pad.addSubview(knob)
        pad.addGestureRecognizer(UIPanGestureRecognizer(target:self,action:#selector(steer(_:))))
        pad.accessibilityLabel = "Déplacer le repère"
        speedPanel.isHidden = false
        style(speedPanel,radius:19)
        let savedSpeed = defaults.integer(forKey:"stick-speed")
        boost.selectedSegmentIndex = multipliers.indices.contains(savedSpeed) ? savedSpeed : 0
        boost.accessibilityLabel = "Accélération du joystick uniquement"
        boost.addTarget(self,action:#selector(setBoost),for:.valueChanged)
        speed.addTarget(self,action:#selector(refreshVelocity),for:.valueChanged)
        velocity.font = .monospacedDigitSystemFont(ofSize:12,weight:.semibold)
        velocity.textAlignment = .center
        velocity.adjustsFontSizeToFitWidth = true
        velocity.minimumScaleFactor = 0.75
        refreshVelocity()
        let preferredSpeedWidth = speedPanel.widthAnchor.constraint(equalToConstant:210)
        preferredSpeedWidth.priority = .defaultHigh
        preferredSpeedWidth.isActive = true
        let speedBox = UIStackView(arrangedSubviews:[velocity,boost])
        speedBox.axis = .vertical
        speedBox.spacing = 5
        speedBox.translatesAutoresizingMaskIntoConstraints = false
        speedPanel.addSubview(speedBox)
        for v in [top,panel,pad,speedPanel] { view.addSubview(v);v.translatesAutoresizingMaskIntoConstraints = false }
        bar.translatesAutoresizingMaskIntoConstraints = false
        card.translatesAutoresizingMaskIntoConstraints = false
        let safe = view.safeAreaLayoutGuide
        NSLayoutConstraint.activate([
            top.topAnchor.constraint(equalTo:safe.topAnchor,constant:8),
            top.leadingAnchor.constraint(equalTo:safe.leadingAnchor,constant:12),
            top.trailingAnchor.constraint(equalTo:safe.trailingAnchor,constant:-12),
            bar.leadingAnchor.constraint(equalTo:top.leadingAnchor,constant:15),
            bar.trailingAnchor.constraint(equalTo:top.trailingAnchor,constant:-12),
            bar.topAnchor.constraint(equalTo:top.topAnchor,constant:3),
            bar.bottomAnchor.constraint(equalTo:top.bottomAnchor,constant:-3),
            panel.leadingAnchor.constraint(equalTo:safe.leadingAnchor,constant:12),
            panel.trailingAnchor.constraint(equalTo:safe.trailingAnchor,constant:-12),
            panel.bottomAnchor.constraint(equalTo:safe.bottomAnchor,constant:-28),
            card.leadingAnchor.constraint(equalTo:panel.leadingAnchor,constant:17),
            card.trailingAnchor.constraint(equalTo:panel.trailingAnchor,constant:-17),
            card.topAnchor.constraint(equalTo:panel.topAnchor,constant:12),
            card.bottomAnchor.constraint(equalTo:panel.bottomAnchor,constant:-13),
            speedPanel.centerYAnchor.constraint(equalTo:pad.centerYAnchor),
            speedPanel.leadingAnchor.constraint(equalTo:pad.trailingAnchor,constant:10),
            speedPanel.widthAnchor.constraint(lessThanOrEqualToConstant:218),
            speedPanel.trailingAnchor.constraint(lessThanOrEqualTo:panel.trailingAnchor),
            speedBox.leadingAnchor.constraint(equalTo:speedPanel.leadingAnchor,constant:10),
            speedBox.trailingAnchor.constraint(equalTo:speedPanel.trailingAnchor,constant:-10),
            speedBox.topAnchor.constraint(equalTo:speedPanel.topAnchor,constant:9),
            speedBox.bottomAnchor.constraint(equalTo:speedPanel.bottomAnchor,constant:-9),
            pad.widthAnchor.constraint(equalToConstant:76),pad.heightAnchor.constraint(equalToConstant:76),
            pad.leadingAnchor.constraint(equalTo:panel.leadingAnchor,constant:3),
            pad.bottomAnchor.constraint(equalTo:panel.topAnchor,constant:-12)
        ])
        map.setRegion(MKCoordinateRegion(center:Point(latitude:45.5017,longitude:-73.5673),latitudinalMeters:4000,longitudinalMeters:4000),animated:false)
        if let d = defaults.data(forKey:"library"),let items = try? JSONDecoder().decode([Trip].self,from:d){ library = items }
        update()
    }
    func suspend(){
        request?.cancel()
        request = nil
        manual = nil
        pause()
    }
    func startClock(){
        guard timer == nil else {return}
        tickTime = CACurrentMediaTime()
        timer = Timer.scheduledTimer(withTimeInterval:0.05,repeats:true){ [weak self] _ in self?.tick() }
    }
    func stopClock(){
        timer?.invalidate()
        timer = nil
    }
    func menuSheet(_ title:String,_ text:String? = nil) -> UIAlertController {
        pause()
        let a = UIAlertController(title:title,message:text,preferredStyle:.actionSheet)
        a.addAction(UIAlertAction(title:"Annuler",style:.cancel){ _ in })
        a.popoverPresentationController?.sourceView = panel
        a.popoverPresentationController?.sourceRect = panel.bounds
        return a
    }
    func item(_ a:UIAlertController,_ title:String,_ action:@escaping ()->Void) {
        a.addAction(UIAlertAction(title:title,style:.default){_ in action()})
    }
    func alert(_ message:String){
        let a = UIAlertController(title:"GHSTX",message:message,preferredStyle:.alert)
        a.addAction(UIAlertAction(title:"OK",style:.default))
        present(a,animated:true)
    }
    @objc func drop(_ g:UILongPressGestureRecognizer){
        guard g.state == .began else {return}
        search.resignFirstResponder()
        let p = map.convert(g.location(in:map),toCoordinateFrom:map)
        choose(p)
    }
    func choose(_ p:Point){
        guard presentedViewController == nil else {return}
        guard usable(p) else {alert("Latitude entre −85,051128 et 85,051128. Longitude entre −180 et 180.");return}
        request?.cancel()
        request = nil
        UIImpactFeedbackGenerator(style:.light).impactOccurred()
        ripple(at:p)
        pause()
        selected = p
        let preview = MKPointAnnotation()
        preview.coordinate = p
        map.addAnnotation(preview)
        pendingPin = preview
        showStatus("Point choisi · Appliquer pour simuler sur l’iPhone")
        update()
        pop(sendButton)
    }
    func searchBarSearchButtonClicked(_ searchBar:UISearchBar){
        searchBar.resignFirstResponder()
        request?.cancel()
        request = nil
        guard let q = searchBar.text,!q.isEmpty else {return}
        let parts = q.split(separator:",",omittingEmptySubsequences:false)
        if parts.count == 2,let lat = Double(parts[0].trimmingCharacters(in:.whitespaces)),
           let lon = Double(parts[1].trimmingCharacters(in:.whitespaces)) {
            focus(Point(latitude:lat,longitude:lon))
            return
        }
        let r = MKLocalSearch.Request()
        r.naturalLanguageQuery = q
        r.region = map.region
        let task = MKLocalSearch(request:r)
        request = task
        task.start { [weak self,weak task] response,_ in
            guard let self = self, let task = task, self.request === task, self.presentedViewController == nil else {return}
            self.request = nil
            guard let results = response?.mapItems,!results.isEmpty else {self.alert("Aucun résultat. Vérifie la connexion ou saisis les coordonnées, par exemple 45.5017, -73.5673.");return}
            let a = self.menuSheet("Résultats")
            for m in results.prefix(6) {
                self.item(a,m.placemark.title ?? m.name ?? "Lieu"){ self.focus(m.placemark.coordinate) }
            }
            self.present(a,animated:true)
        }
    }
    func focus(_ p:Point){
        guard usable(p) else {alert("Latitude entre −85,051128 et 85,051128. Longitude entre −180 et 180.");return}
        map.setRegion(MKCoordinateRegion(center:p,latitudinalMeters:1200,longitudinalMeters:1200),animated:false)
        choose(p)
    }
    private let backStep = UIButton(type:.system)
    private var removedStep:(index:Int,point:Point)?
    private func removeStop(_ index:Int){
        guard gps.indices.contains(index) else {return}
        var points = gps
        let old = points.remove(at:index)
        replace(points)
        removedStep = (index,old)
        showStatus("Étape retirée · rétablir dans le menu")
        if !points.isEmpty {fit()}
    }
    private func undoStep(){
        if selected != nil { deselect(); showStatus("Repère retiré");return }
        if !gps.isEmpty {removeStop(gps.count-1)}
    }
    private func restoreStep(){
        guard let old = removedStep,old.index <= gps.count else {return}
        var points = gps
        points.insert(old.point,at:old.index)
        replace(points)
        showStatus("Étape rétablie")
    }
    private func stopsList(){
        guard !gps.isEmpty else {return}
        let sheet = GHSTXStops(points:gps)
        sheet.choose = {[weak self] i in
            guard let self = self,self.gps.indices.contains(i) else {return}
            self.map.setRegion(MKCoordinateRegion(center:self.gps[i],latitudinalMeters:800,longitudinalMeters:800),animated:self.motion)
        }
        sheet.remove = {[weak self] i in self?.removeStop(i)}
        let nav = UINavigationController(rootViewController:sheet)
        nav.overrideUserInterfaceStyle = .dark
        if let slide = nav.sheetPresentationController {
            slide.detents = [.medium(),.large()]
            slide.prefersGrabberVisible = true
            slide.preferredCornerRadius = 28
        }
        present(nav,animated:true)
    }
    func menu(){
        search.resignFirstResponder()
        pause()
        let drawer = GHSTXDrawer()
        drawer.group("Cet iPhone")
        #if GHSTX_CELL
        drawer.row("cellularbars","Données mobiles","4G / 5G / LTE · démarrage guidé"){[weak self] in self?.mobileStart()}
        drawer.row("network","Clash Mi","Configurer le profil VPN local"){ [weak self] in
            guard let self = self else { return }
            let panel = UIHostingController(rootView: ClashSetup())
            panel.sheetPresentationController?.prefersGrabberVisible = true
            self.present(panel, animated: true)
        }
        #endif
        drawer.row("antenna.radiowaves.left.and.right","Connexion GPS",(engineReady || openSession) ? "Moteur prêt · réglages" : "Configurer le jumelage"){[weak self] in self?.setup()}
        drawer.row("location.fill","Ma position","Recentrer avec la mesure iOS"){[weak self] in self?.verifyLocation(recenter:true)}
        drawer.row("scope","Vérifier la position","Comparer au dernier point appliqué"){[weak self] in self?.verifyLocation()}
        if remembered != nil {drawer.row("clock.arrow.circlepath","Dernier point","Replacer, appliquer ou oublier"){[weak self] in self?.restorePoint()}}
        drawer.group("Carte et trajet")
        if selected != nil {drawer.row("mappin.slash","Retirer le repère","Conserver le trajet"){[weak self] in self?.deselect()}}
        if !gps.isEmpty {
            drawer.row("arrow.uturn.backward","Annuler la dernière étape","Retirer le dernier point du trajet"){[weak self] in
                guard let self = self else {return}
                self.removeStop(self.gps.count-1)
            }
            drawer.row("list.number","Modifier les étapes","Balayer une étape pour la supprimer"){[weak self] in self?.stopsList()}
            drawer.row("arrow.up.left.and.arrow.down.right","Cadrer le trajet","Afficher toutes les étapes"){[weak self] in self?.deselect();self?.fit()}
        }
        if removedStep != nil {drawer.row("arrow.uturn.forward","Rétablir l’étape","Annuler la suppression"){[weak self] in self?.restoreStep()}}
        if total > 0 {
            drawer.row("backward.end","Revenir au départ","Lecture du trajet dans GHSTX"){[weak self] in self?.progress = 0;self?.manual = nil;self?.deselect()}
            drawer.row("repeat",repeatRoute ? "Désactiver la boucle":"Lire en boucle","Lecture locale"){[weak self] in self?.repeatRoute.toggle();self?.update()}
        }
        drawer.row("square.3.layers.3d",map.mapType == .standard ? "Vue satellite":"Carte standard","Changer le fond de carte"){[weak self] in
            guard let self = self else {return}
            self.map.mapType = self.map.mapType == .standard ? .hybrid : .standard
        }
        drawer.group("Bibliothèque")
        drawer.row("bookmark","Favoris","Lieux et trajets enregistrés"){[weak self] in self?.saved()}
        if let p = target {drawer.row("doc.on.doc","Copier les coordonnées",format(p)){UIPasteboard.general.string = self.format(p)}}
        drawer.row("square.and.arrow.down","Importer un GPX","Depuis Fichiers"){[weak self] in
            let d = UIDocumentPickerViewController(forOpeningContentTypes:[.data],asCopy:true)
            d.delegate = self
            self?.present(d,animated:true)
        }
        if !gps.isEmpty {
            drawer.row("square.and.arrow.up","Exporter le trajet","Partager au format GPX"){[weak self] in self?.exportGPX()}
            drawer.row("trash","Effacer le trajet","Sans modifier la position de l’iPhone",danger:true){[weak self] in
                guard let self = self else {return}
                let a = self.menuSheet("Effacer le trajet ?")
                a.addAction(UIAlertAction(title:"Effacer",style:.destructive){_ in self.replace([])})
                self.present(a,animated:true)
            }
        }
        drawer.group("À propos")
        drawer.row("info.circle","GHSTX 0.5.4","TLocation 1.6.0 · AGPL-3.0"){[weak self] in self?.alert("Moteur TLocation par truongkma, dérivé de StikDebug. Licence AGPL-3.0 incluse. La position renvoyée par iOS peut être simulée.")}
        present(drawer,animated:true)
    }

    func save(_ explicit:[Point]? = nil){
        let ps = explicit ?? (selected.map {[$0]} ?? gps)
        guard !ps.isEmpty else {alert("Appuie longuement sur la carte pour choisir un point.");return}
        let a = UIAlertController(title:"Ajouter aux favoris",message:nil,preferredStyle:.alert)
        a.addTextField { $0.placeholder = "Nom" }
        a.addAction(UIAlertAction(title:"Annuler",style:.cancel){ _ in })
        a.addAction(UIAlertAction(title:"Enregistrer",style:.default){[weak a] _ in
            let s = a?.textFields?.first?.text ?? ""
            self.library.insert(Trip(s.isEmpty ? self.format(ps[0]):String(s.prefix(60)),ps),at:0)
            self.persist()
        })
        present(a,animated:true)
    }
    func persist(){defaults.set(try? JSONEncoder().encode(library),forKey:"library")}
    func saved(){
        if library.isEmpty {alert("Enregistre un lieu ou un trajet pour le retrouver ici.");return}
        let a = menuSheet("Favoris")
        for (i,t) in library.enumerated(){
            item(a,t.name){
                let b = self.menuSheet(t.name)
                self.item(b,"Ouvrir"){self.replace(t.points);self.fit()}
                b.addAction(UIAlertAction(title:"Supprimer",style:.destructive){_ in self.library.remove(at:i);self.persist()})
                self.present(b,animated:true)
            }
        }
        present(a,animated:true)
    }
    func replace(_ ps:[Point]){
        guard ps.count <= 5000, ps.allSatisfy(usable) else {alert("Trajet invalide ou plus de 5 000 étapes.");return}
        pause()
        selected = nil
        pendingPin = nil
        removedStep = nil
        gps = ps
        progress = 0
        manual = nil
        lengths = [0]
        for (p,q) in zip(ps,ps.dropFirst()){
            let d = CLLocation(latitude:p.latitude,longitude:p.longitude).distance(from:CLLocation(latitude:q.latitude,longitude:q.longitude))
            let next = total+d
            lengths.append(next)
        }
        defaults.set(try? JSONEncoder().encode(Trip("",ps)),forKey:"current")
        reveal?.invalidate()
        map.removeOverlays(map.overlays)
        map.removeAnnotations(map.annotations)
        if ps.count>1 {map.addOverlay(MKPolyline(coordinates:ps,count:ps.count))}
        if let last = ps.last,ps.count>1 {let p = MKPointAnnotation();p.coordinate = last;p.title = "Arrivée";map.addAnnotation(p)}
        if let first = ps.first {marker.coordinate = first;marker.title = "Aperçu";map.addAnnotation(marker)}
        update()
    }
    func fit(){
        if let p = selected {map.setCenter(p,animated:motion);return}
        guard map.bounds.height > 0, map.bounds.width > 0 else {return}
        if let line = map.overlays.first, total > 0 {
            var rect = line.boundingMapRect
            if rect.size.width<100 {rect = rect.insetBy(dx:-100,dy:0)}
            if rect.size.height<100 {rect = rect.insetBy(dx:0,dy:-100)}
            map.setVisibleMapRect(rect,edgePadding:UIEdgeInsets(top:min(125,map.bounds.height*0.2),left:min(46,map.bounds.width*0.2),bottom:min(265,map.bounds.height*0.4),right:min(46,map.bounds.width*0.2)),animated:true)
        } else if let p = gps.first {map.setRegion(MKCoordinateRegion(center:p,latitudinalMeters:1000,longitudinalMeters:1000),animated:true)}
    }
    func mapView(_ mapView:MKMapView,rendererFor overlay:MKOverlay)->MKOverlayRenderer {
        guard let line = overlay as? MKPolyline else {return MKOverlayRenderer(overlay:overlay)}
        let r = MKPolylineRenderer(polyline:line)
        r.strokeColor = accent
        r.lineWidth = 5.5
        animateLine(r)
        return r
    }
    func location(_ m:Double)->Point?{
        guard gps.count > 1, lengths.count == gps.count, m.isFinite, m > 0 else {return gps.first}
        if m>=total {return gps.last}
        var a = 0,b = gps.count-1
        while b-a>1 {let k = (a+b)/2;if lengths[k]<=m {a = k}else{b = k}}
        let t = (m-lengths[a])/max(lengths[b]-lengths[a],0.000001)
        let p = gps[a],q = gps[b]
        let dx = (q.longitude-p.longitude+540).truncatingRemainder(dividingBy:360)-180
        return Point(latitude:p.latitude+(q.latitude-p.latitude)*t,longitude:(p.longitude+dx*t+540).truncatingRemainder(dividingBy:360)-180)
    }
    @objc func pause(){
        stopClock()
        running = false
        steering = .zero
        if motion && !knob.transform.isIdentity {
            UIView.animate(withDuration:0.48,delay:0,usingSpringWithDamping:0.59,initialSpringVelocity:0.5,options:[.beginFromCurrentState,.allowUserInteraction],animations:{self.knob.transform = .identity},completion:nil)
        }else{knob.transform = .identity}
        update()
    }
    @objc func scrub(){selected = nil;pendingPin = nil;stopClock();running = false;manual = nil;progress = Double(slider.value)*total;update()}
    @objc func toggle(){
        guard total>0 else {alert("Ajoute deux étapes distinctes par appui long sur la carte.");return}
        deselect()
        manual = nil
        if progress>=total {progress = 0}
        running.toggle()
        UISelectionFeedbackGenerator().selectionChanged()
        if running { startClock() } else { stopClock() }
        tickTime = CACurrentMediaTime()
        update()
    }
    @objc func steer(_ g:UIPanGestureRecognizer){
        switch g.state {
        case .began,.changed:
            let origin = selected ?? current
            if gps.isEmpty {replace([origin])}
            if selected != nil {deselect()}
            guard !gps.isEmpty else {return}
            running = false
            startClock()
            if manual == nil {manual = origin}
            let v = g.translation(in:pad),n = max(22,hypot(v.x,v.y))
            steering = CGPoint(x:v.x/n,y:v.y/n)
            knob.transform = CGAffineTransform(translationX:22*steering.x,y:22*steering.y)
        case .ended:
            let p = current
            manual = nil
            pause()
            choose(p)
        default:
            manual = nil
            pause()
        }
    }
    func tick(){
        let t = CACurrentMediaTime(),dt = min(max(t-tickTime,0),0.25)
        let step = dt*speedMps
        tickTime = t
        if running {
            guard total > 0 else {pause();return}
            progress += step
            if progress>=total {progress = repeatRoute ? progress.truncatingRemainder(dividingBy:total):total;running = repeatRoute;if !running {stopClock()}}
        }else if steering != .zero,let p = manual {
            manual = manualStep(p,vector:steering,dt:dt)
            map.setCenter(current,animated:false)
        }else{return}
        update()
    }
    func update(){
        let picked = target
        label.text = picked.map {format($0)} ?? "Choisir un lieu"
        let km = String(format:"%.2f km",total/1000)
        info.text = total > 0 ? "\(gps.count) étapes · \(km) · lecture locale" : "Moteur intégré · point fixe"
        if selected != nil { info.text = "Point prêt à appliquer à l’iPhone" }
        backStep.isEnabled = selected != nil || !gps.isEmpty
        backStep.accessibilityLabel = selected == nil ? "Annuler la dernière étape":"Retirer le repère"
        addButton.isHidden = selected == nil
        sendButton.setTitle(picked == nil ? "  Configurer":"  Appliquer",for:.normal)
        transport.isHidden = collapsed || total == 0
        slider.isHidden = collapsed || total == 0
        mode.text = running ? "LECTURE LOCALE" : (selected == nil ? "POSITION IPHONE":"REPÈRE SÉLECTIONNÉ")
        mode.textColor = accent
        if lastPlaying != running || lastCount != gps.count {
            if lastPlaying != nil && lastPlaying != running {pop(play)}
            if lastCount >= 0 && lastCount != gps.count && motion {
                UIView.transition(with:label,duration:0.23,options:[.transitionCrossDissolve,.allowUserInteraction],animations:{self.label.layoutIfNeeded()},completion:nil)
            }
            lastCount = gps.count
            lastPlaying = running
            play.setImage(UIImage(systemName:running ? "pause.fill":"play.fill"),for:.normal)
            play.accessibilityLabel = running ? "Pause":"Lire le trajet"
        }
        if !gps.isEmpty {
            let p = current
            if usable(p) {
                marker.coordinate = p
                if running {
                    let point = map.convert(p,toPointTo:map)
                    if point.y < 115 || point.y > panel.frame.minY-25 || point.x < 20 || point.x > map.bounds.width-20 {
                        map.setCenter(p,animated:false)
                    }
                }
            }
        }
        slider.isEnabled = total > 0
        play.isEnabled = total > 0
        if !slider.isTracking {slider.value = total>0 ? Float(progress/total):0}
    }
    func documentPicker(_ controller:UIDocumentPickerViewController,didPickDocumentsAt urls:[URL]){
        guard let url = urls.first,let size = try? url.resourceValues(forKeys:[.fileSizeKey]).fileSize,size<=4000000,let data = try? Data(contentsOf:url),let s = String(data:data,encoding:.utf8),!s.uppercased().contains("<!DOCTYPE") else {alert("Choisis un fichier GPX UTF-8 de moins de 4 Mo.");return}
        let parser = XMLParser(data:data),reader = GPXReader()
        parser.delegate = reader
        parser.shouldResolveExternalEntities = false
        parser.shouldProcessNamespaces = true
        guard parser.parse(),!reader.failed,!reader.points.isEmpty else {alert("GPX invalide. Maximum de 5 000 points.");return}
        replace(reader.points)
        fit()
    }
    func exportGPX(){
        guard !gps.isEmpty else {alert("Ajoute un repère.");return}
        let body = gps.map { "<trkpt lat=\"\($0.latitude)\" lon=\"\($0.longitude)\"/>" }.joined(separator:"\n")
        let xml = "<gpx version=\"1.1\" creator=\"GHSTX\" xmlns=\"http://www.topografix.com/GPX/1/1\"><trk><trkseg>"+body+"</trkseg></trk></gpx>"
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("GHSTX.gpx")
        do {try xml.write(to:url,atomically:true,encoding:.utf8)}catch{alert("Échec de l’exportation.");return}
        let a = UIActivityViewController(activityItems:[url],applicationActivities:nil)
        a.popoverPresentationController?.sourceView = panel
        present(a,animated:true)
    }
}

#if targetEnvironment(simulator)
extension Studio {
    func runChecks() {
        let env = ProcessInfo.processInfo.environment
        let phase = env["GHSTX_PHASE"] ?? ""
        precondition(view.window != nil && map.bounds.width > 0 && map.bounds.height > 0)
        precondition(windowSceneReady)
        let a = Point(latitude:45.5017,longitude:-73.5673)
        let b = Point(latitude:45.504,longitude:-73.566)
        var calls = 0
        let signal = GHSTXCommand(a) { _, _ in calls += 1 }
        signal.finish(true)
        signal.finish(false)
        precondition(calls == 1)
        precondition(!signal.claim())
        let waiting = GHSTXCommand(a) { _, _ in calls += 1 }
        precondition(waiting.claim())
        precondition(!waiting.claim())
        waiting.finish(true)
        waiting.finish(false)
        precondition(calls == 2)
        if phase == "restore" {
            precondition(remembered?.latitude == a.latitude)
            changePanel()
            precondition(collapsed && pad.isHidden && speedPanel.isHidden)
            changePanel()
            precondition(!collapsed && !pad.isHidden)
            defaults.removeObject(forKey:holdKey)
            refreshRecall()
            precondition(gps.count == 2 && total > 100 && abs(current.latitude-a.latitude) < 0.00001)
            precondition(!running && timer == nil)
        } else {
            precondition(phase == "first" && gps.isEmpty)
            precondition(!usable(Point(latitude:.nan,longitude:0)))
            precondition(!usable(Point(latitude:91,longitude:0)))
            precondition(!usable(Point(latitude:0,longitude:181)))
            let base = speedMps
            let east = CGPoint(x:1,y:0)
            for i in multipliers.indices {
                boost.selectedSegmentIndex = i
                refreshVelocity()
                precondition(abs(manualMps - base*multipliers[i]) < 0.00001)
                let next = manualStep(a,vector:east,dt:0.1)
                precondition(next.longitude > a.longitude && usable(next))
                precondition(speedMps == base)
            }
            let edge = manualStep(Point(latitude:0,longitude:179.999999),vector:east,dt:0.25)
            precondition(usable(edge) && edge.longitude < 0)
            boost.selectedSegmentIndex = 0
            refreshVelocity()
            replace([a])
            precondition(!play.isEnabled && current.latitude == a.latitude)
            replace([a,a])
            precondition(total == 0 && !play.isEnabled)
            replace([Point(latitude:0,longitude:179),Point(latitude:0,longitude:-179)])
            let mid = location(total/2)
            precondition(abs(abs(mid?.longitude ?? 0)-180) < 0.00001)
            replace([a,a,b])
            toggle()
            precondition(running && timer != nil)
            tickTime -= 0.1
            tick()
            precondition(progress > 0)
            slider.value = 0.5
            scrub()
            precondition(!running && timer == nil && current.latitude > a.latitude && current.latitude < b.latitude)
            progress = total-0.001
            toggle()
            tickTime -= 0.1
            tick()
            precondition(!running && timer == nil && progress == total)
            repeatRoute = true
            progress = total-0.001
            toggle()
            tickTime -= 0.1
            tick()
            precondition(running && progress < total)
            suspend()
            precondition(!running && timer == nil)
            repeatRoute = false
            replace([])
            precondition(gps.isEmpty && !play.isEnabled)
            choose(a)
            precondition(selected?.latitude == a.latitude)
            addStop()
            precondition(gps.count == 1 && selected == nil)
            choose(b)
            undoStep()
            precondition(selected == nil && gps.count == 1)
            replace([a,b,a])
            removeStop(1)
            precondition(gps.count == 2 && total == 0)
            restoreStep()
            precondition(gps.count == 3 && gps[1].latitude == b.latitude)
            undoStep()
            precondition(gps.count == 2 && gps.last?.latitude == b.latitude)
            recenter(on:CLLocation(latitude:b.latitude,longitude:b.longitude))
            precondition(iosPin.coordinate.latitude == b.latitude && gps.count == 2)
            record(a)
            replace([a,b])
            fit()
        }
        DispatchQueue.main.asyncAfter(deadline:.now()+1.5) { [weak self] in
            guard let self = self, self.view.window != nil else {return}
            let file = FileManager.default.urls(for:.documentDirectory,in:.userDomainMask)[0].appendingPathComponent("passed-"+phase)
            do {try Data("OK".utf8).write(to:file,options:.atomic)} catch {fatalError("Could not write test result")}
        }
    }
    var windowSceneReady: Bool { view.window?.windowScene?.delegate is GHSTXSceneDelegate }
}
#endif



final class GHSTXDrawer:UIViewController {
    private let list = UIStackView()
    private var section = UIStackView()
    private let mint = UIColor(red:0.32,green:0.89,blue:0.72,alpha:1)
    init(){
        super.init(nibName:nil,bundle:nil)
        overrideUserInterfaceStyle = .dark
        modalPresentationStyle = .pageSheet
        if let sheet = sheetPresentationController {
            sheet.detents = [.custom(identifier:.init("studio")){ $0.maximumDetentValue*0.68 },.large()]
            sheet.prefersGrabberVisible = true
            sheet.preferredCornerRadius = 30
        }
        list.axis = .vertical
        list.spacing = 10
    }
    required init?(coder:NSCoder){return nil}
    override func viewDidLoad(){
        super.viewDidLoad()
        view.backgroundColor = UIColor(white:0.075,alpha:1)
        let title = UILabel()
        title.text = "GHSTX"
        title.font = .systemFont(ofSize:22,weight:.bold)
        let close = UIButton(type:.custom)
        close.tintColor = .white
        close.setImage(UIImage(systemName:"xmark"),for:.normal)
        close.accessibilityLabel = "Fermer"
        close.backgroundColor = UIColor(white:0.19,alpha:1)
        close.layer.cornerRadius = 20
        close.addAction(UIAction{[weak self] _ in self?.dismiss(animated:true)},for:.touchUpInside)
        let header = UIStackView(arrangedSubviews:[title,close])
        header.alignment = .center
        let scroll = UIScrollView()
        scroll.showsVerticalScrollIndicator = false
        for v in [header,scroll] {v.translatesAutoresizingMaskIntoConstraints = false;view.addSubview(v)}
        scroll.addSubview(list)
        list.translatesAutoresizingMaskIntoConstraints = false
        let guide = scroll.contentLayoutGuide
        NSLayoutConstraint.activate([
            close.heightAnchor.constraint(equalToConstant:40),close.widthAnchor.constraint(equalToConstant:40),
            header.topAnchor.constraint(equalTo:view.safeAreaLayoutGuide.topAnchor,constant:21),
            header.leadingAnchor.constraint(equalTo:view.leadingAnchor,constant:22),
            header.trailingAnchor.constraint(equalTo:view.trailingAnchor,constant:-18),
            scroll.topAnchor.constraint(equalTo:header.bottomAnchor,constant:8),
            scroll.bottomAnchor.constraint(equalTo:view.bottomAnchor),
            scroll.leadingAnchor.constraint(equalTo:view.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo:view.trailingAnchor),
            list.topAnchor.constraint(equalTo:guide.topAnchor,constant:6),
            list.leadingAnchor.constraint(equalTo:guide.leadingAnchor,constant:16),
            list.trailingAnchor.constraint(equalTo:guide.trailingAnchor,constant:-16),
            list.bottomAnchor.constraint(equalTo:guide.bottomAnchor,constant:-42),
            list.widthAnchor.constraint(equalTo:scroll.frameLayoutGuide.widthAnchor,constant:-32)
        ])
        if !UIAccessibility.isReduceMotionEnabled {
            for (i,v) in list.arrangedSubviews.enumerated(){
                v.alpha = 0
                v.transform = CGAffineTransform(translationX:0,y:14)
                UIView.animate(withDuration:0.4,delay:0.035*Double(i),usingSpringWithDamping:0.87,initialSpringVelocity:0.4,options:[.allowUserInteraction],animations:{v.alpha = 1;v.transform = .identity},completion:nil)
            }
        }
    }
    func group(_ name:String){
        let title = UILabel()
        title.text = "  "+name
        title.font = .systemFont(ofSize:14,weight:.semibold)
        title.textColor = .secondaryLabel
        list.addArrangedSubview(title)
        section = UIStackView()
        section.axis = .vertical
        section.backgroundColor = UIColor(white:0.137,alpha:1)
        section.layer.cornerCurve = .continuous
        section.layer.cornerRadius = 21
        section.clipsToBounds = true
        list.addArrangedSubview(section)
        list.setCustomSpacing(22,after:section)
    }
    func row(_ symbol:String,_ name:String,_ note:String,danger:Bool = false,run:@escaping ()->Void){
        let b = UIButton(type:.custom)
        let picture = UIImageView(image:UIImage(systemName:symbol))
        picture.tintColor = danger ? .systemRed : mint
        picture.contentMode = .scaleAspectFit
        let title = UILabel()
        title.font = .systemFont(ofSize:16,weight:.medium)
        title.text = name
        title.textColor = danger ? .systemRed : .white
        title.numberOfLines = 0
        let sub = UILabel()
        sub.font = .systemFont(ofSize:13)
        sub.textColor = .secondaryLabel
        sub.numberOfLines = 0
        sub.text = note
        let labels = UIStackView(arrangedSubviews:[title,sub])
        labels.axis = .vertical
        labels.spacing = 3
        let arrow = UIImageView(image:UIImage(systemName:"chevron.right"))
        arrow.contentMode = .scaleAspectFit
        arrow.tintColor = .tertiaryLabel
        let stack = UIStackView(arrangedSubviews:[picture,labels,arrow])
        stack.isUserInteractionEnabled = false
        stack.alignment = .center
        stack.spacing = 14
        stack.translatesAutoresizingMaskIntoConstraints = false
        b.addSubview(stack)
        b.accessibilityLabel = name
        b.accessibilityHint = note
        NSLayoutConstraint.activate([
            picture.widthAnchor.constraint(equalToConstant:24),arrow.widthAnchor.constraint(equalToConstant:10),
            stack.leadingAnchor.constraint(equalTo:b.leadingAnchor,constant:17),
            stack.trailingAnchor.constraint(equalTo:b.trailingAnchor,constant:-16),
            stack.topAnchor.constraint(equalTo:b.topAnchor,constant:14),
            stack.bottomAnchor.constraint(equalTo:b.bottomAnchor,constant:-14)])
        b.addAction(UIAction{[weak b] _ in b?.backgroundColor = UIColor.white.withAlphaComponent(0.08)},for:.touchDown)
        b.addAction(UIAction{[weak b] _ in b?.backgroundColor = .clear},for:[.touchDragExit,.touchCancel,.touchUpOutside])
        b.addAction(UIAction{[weak self] _ in
            UISelectionFeedbackGenerator().selectionChanged()
            self?.dismiss(animated:true,completion:run)
        },for:.touchUpInside)
        section.addArrangedSubview(b)
    }
}
final class GHSTXStops:UITableViewController {
    let points:[Point]
    var choose:((Int)->Void)?
    var remove:((Int)->Void)?
    init(points:[Point]){
        self.points = points
        super.init(style:.insetGrouped)
        title = "Étapes"
        navigationItem.rightBarButtonItem = UIBarButtonItem(barButtonSystemItem:.done,target:self,action:#selector(closeList))
    }
    required init?(coder:NSCoder){return nil}
    @objc private func closeList(){dismiss(animated:true)}
    override func tableView(_ tableView:UITableView,numberOfRowsInSection section:Int)->Int {points.count}
    override func tableView(_ tableView:UITableView,cellForRowAt indexPath:IndexPath)->UITableViewCell {
        let c = tableView.dequeueReusableCell(withIdentifier:"stop") ?? UITableViewCell(style:.subtitle,reuseIdentifier:"stop")
        let p = points[indexPath.row]
        c.textLabel?.text = "Étape \(indexPath.row+1)"
        c.detailTextLabel?.text = String(format:"%.6f, %.6f",p.latitude,p.longitude)
        c.accessoryType = .disclosureIndicator
        return c
    }
    override func tableView(_ tableView:UITableView,didSelectRowAt indexPath:IndexPath){
        let action = choose
        dismiss(animated:true){action?(indexPath.row)}
    }
    override func tableView(_ tableView:UITableView,trailingSwipeActionsConfigurationForRowAt indexPath:IndexPath)->UISwipeActionsConfiguration?{
        let deletion = UIContextualAction(style:.destructive,title:"Supprimer"){[weak self] _,_,finish in
            let action = self?.remove
            finish(true)
            self?.dismiss(animated:true){action?(indexPath.row)}
        }
        return UISwipeActionsConfiguration(actions:[deletion])
    }
}


// All delivery and completion methods run on the main thread.
// A pending request is retried only until the engine claims it. A claimed
// request cannot be executed twice, and a finished request cannot arrive late.
final class GHSTXCommand {
    static let channel = Notification.Name("ca.ghstx.locationCommand")
    let point: Point?
    private(set) var received = false
    private var completion: ((Bool, String?) -> Void)?
    var waitingReason: String?
    var isAwaitingAcceptance: Bool { !received && completion != nil }
    init(_ point: Point?, completion: @escaping (Bool, String?) -> Void) {
        self.point = point
        self.completion = completion
    }
    @discardableResult
    func claim() -> Bool {
        guard isAwaitingAcceptance else { return false }
        received = true
        return true
    }
    func submit() {
        let deadline = Date().addingTimeInterval(8)
        deliver(until: deadline)
    }
    private func deliver(until deadline: Date) {
        guard isAwaitingAcceptance else { return }
        NotificationCenter.default.post(name: Self.channel, object: self)
        guard isAwaitingAcceptance else { return }
        if Date() >= deadline {
            finish(false, reason: waitingReason ?? "Moteur non joignable : aucun accusé de réception interne (avant le GPS). Ferme et rouvre GHSTX.")
            return
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) {
            self.deliver(until: deadline)
        }
    }
    func finish(_ success: Bool, reason: String? = nil) {
        let callback = completion
        completion = nil
        callback?(success, reason)
    }
}

#if GHSTX_DEVICE
import SwiftUI
struct GHSTXScreen: UIViewControllerRepresentable {
    let ready:Bool
    let configure:()->Void
    func makeUIViewController(context:Context)->Studio {
        let screen = Studio()
        screen.engineReady = ready
        screen.configureEngine = configure
        NotificationCenter.default.addObserver(screen,selector:#selector(Studio.onInactive),name:UIApplication.willResignActiveNotification,object:nil)
        return screen
    }
    func updateUIViewController(_ screen:Studio,context:Context){
        screen.engineReady = ready
        screen.configureEngine = configure
    }
}
extension Studio {
    @objc func onInactive(){suspend()}
}
#endif

