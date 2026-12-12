import UIKit
import MapKit
import CoreLocation
import UniformTypeIdentifiers
import Foundation

typealias Point = CLLocationCoordinate2D

func usable(_ p: Point) -> Bool {
    p.latitude.isFinite && p.longitude.isFinite && abs(p.latitude) <= 85.051128 && abs(p.longitude) <= 180
}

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
    private func setup(){
        let a = menuSheet("Connexion à TLocation","GHSTX transmet le point choisi à TLocation. Installe et configure cette app sur cet iPhone avec LocalDevVPN et ton fichier de jumelage personnel. Connecte le Wi-Fi avant de commencer. Ne partage jamais le fichier de jumelage. Garde TLocation en arrière-plan. GHSTX ne reçoit aucune confirmation de l’état du GPS. Vérifie le résultat dans Plans.")
        item(a,"Guide officiel de TLocation"){
            if let u = URL(string:"https://github.com/truongkma/t-location#readme"){UIApplication.shared.open(u)}
        }
        item(a,"Versions de TLocation"){
            if let u = URL(string:"https://github.com/truongkma/t-location/releases/latest"){UIApplication.shared.open(u)}
        }
        present(a,animated:true)
    }
    private func externalURL(_ point:Point?) -> URL? {
        guard let p = point else {return URL(string:"tlocation://clear-location")}
        guard usable(p) else {return nil}
        let locale = Locale(identifier:"en_US_POSIX")
        let lat = String(format:"%.7f",locale:locale,p.latitude)
        let lon = String(format:"%.7f",locale:locale,p.longitude)
        var c = URLComponents()
        c.scheme = "tlocation"
        c.host = "simulate-location"
        c.queryItems = [URLQueryItem(name:"lat",value:lat),URLQueryItem(name:"lon",value:lon)]
        return c.url
    }
    private func confirmSend(_ point:Point?) {
        guard !queued, presentedViewController == nil else {return}
        pause()
        guard let url = externalURL(point) else {alert("Coordonnées hors limites.");return}
        guard UIApplication.shared.canOpenURL(url) else {
            showStatus("TLocation indisponible sur cet iPhone.")
            setup()
            return
        }
        let msg = point.map {format($0)+"\nTLocation recevra ce point fixe. La position peut changer pour les autres apps de cet iPhone. La demande est mémorisée sans minuterie. Vérifie dans Plans."} ?? "TLocation va recevoir une demande d’arrêt. Vérifie le retour à ta vraie position dans Plans."
        let a = UIAlertController(title:point == nil ? "Rétablir le GPS ?":"Envoyer à TLocation ?",message:msg,preferredStyle:.alert)
        a.addAction(UIAlertAction(title:"Annuler",style:.cancel))
        a.addAction(UIAlertAction(title:point == nil ? "Rétablir":"Envoyer",style:.default){[weak self] _ in
            guard let self = self else {return}
            let old = self.defaults.array(forKey:self.holdKey)
            let previousStop = self.defaults.bool(forKey:"ghstx.stop.requested")
            if let point = point {self.record(point)}
            else {self.defaults.set(true,forKey:"ghstx.stop.requested");self.refreshRecall()}
            self.queued = true
            UIApplication.shared.open(url,options:[:]) { [weak self] opened in
                guard let self = self else {return}
                self.queued = false
                if opened {
                    self.showStatus(point == nil ? "Arrêt demandé · vérifie dans Plans" : "Point envoyé · vérifie dans Plans")
                } else {
                    self.defaults.set(old,forKey:self.holdKey)
                    self.defaults.set(previousStop,forKey:"ghstx.stop.requested")
                    self.refreshRecall()
                    self.showStatus("Échec de l’ouverture de TLocation.")
                }
            }
        })
        present(a,animated:true)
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
    private func verifyLocation(){
        guard !awaiting else {return}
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
        var message = "Position reçue par GHSTX\n"+format(fix.coordinate)+String(format:"\nPrécision annoncée ± %.0f m",fix.horizontalAccuracy)
        if let p = remembered {
            let distance = fix.distance(from:CLLocation(latitude:p.latitude,longitude:p.longitude))
            message += String(format:"\nÉcart au dernier point demandé %.0f m",distance)
        }
        message += "\n\nCette mesure ne confirme pas la position affichée dans les autres apps."
        if presentedViewController == nil {alert(message)} else {showStatus("Mesure iOS · "+format(fix.coordinate))}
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
        let fitButton = icon("arrow.up.left.and.arrow.down.right","Cadrer le trajet"){ [weak self] in self?.fit() }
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
        let eyebrow = stack([mode,UIView(),verify,fold])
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
        actionButton(sendButton,"Envoyer","arrow.up",primary:true){ [weak self] in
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
        showStatus("Point choisi · Envoyer ouvre TLocation")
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
    func menu(){
        search.resignFirstResponder()
        let a = menuSheet("GHSTX","Point fixe via TLocation. Trajets et joystick servent à choisir le point. Pas de diffusion continue.")
        item(a,"Configurer TLocation"){self.setup()}
        item(a,"Vérifier la position iOS"){self.verifyLocation()}
        if self.remembered != nil {item(a,"Dernier point transmis"){self.restorePoint()}}
        if let p = target {item(a,"Copier les coordonnées"){UIPasteboard.general.string = self.format(p)}}
        if selected != nil {item(a,"Retirer le repère"){self.deselect()}}
        item(a,"Lieux et trajets"){self.saved()}
        item(a,"Retirer la dernière étape"){if !self.gps.isEmpty {self.replace(Array(self.gps.dropLast()))}}
        item(a,"Revenir au départ"){self.progress = 0;self.manual = nil;self.update()}
        item(a,repeatRoute ? "Désactiver la boucle":"Lire en boucle"){self.repeatRoute.toggle();self.update()}
        item(a,map.mapType == .standard ? "Vue satellite":"Vue standard"){self.map.mapType = self.map.mapType == .standard ? .hybrid : .standard}
        item(a,"Importer un GPX"){let d = UIDocumentPickerViewController(forOpeningContentTypes:[.data],asCopy:true);d.delegate = self;self.present(d,animated:true)}
        item(a,"Partager le GPX"){self.exportGPX()}
        a.addAction(UIAlertAction(title:"Effacer le trajet",style:.destructive){_ in self.replace([])})
        present(a,animated:true)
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
        info.text = total > 0 ? "\(gps.count) étapes · \(km) · lecture locale" : "Point fixe via TLocation · position à vérifier"
        if selected != nil { info.text = "Point prêt à transmettre à TLocation" }
        addButton.isHidden = selected == nil
        sendButton.setTitle(picked == nil ? "  Configurer":"  Envoyer",for:.normal)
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
        precondition(externalURL(nil)?.absoluteString == "tlocation://clear-location")
        precondition(externalURL(Point(latitude:45.5,longitude:-73.25))?.absoluteString == "tlocation://simulate-location?lat=45.5000000&lon=-73.2500000")
        precondition(externalURL(Point(latitude:92,longitude:0)) == nil)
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

