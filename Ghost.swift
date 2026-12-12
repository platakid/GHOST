import UIKit
import MapKit
import UniformTypeIdentifiers
import Foundation

typealias Point = CLLocationCoordinate2D

@main
class GhostApp: UIResponder, UIApplicationDelegate {
    var window: UIWindow?
    func application(_ application: UIApplication, didFinishLaunchingWithOptions options: [UIApplication.LaunchOptionsKey:Any]?) -> Bool {
        let w = UIWindow(frame: UIScreen.main.bounds)
        w.rootViewController = Studio()
        window = w
        w.makeKeyAndVisible()
        return true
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
            return CLLocationCoordinate2DIsValid(p) ? p : nil
        }
    }
}

final class GPXReader: NSObject, XMLParserDelegate {
    var points: [Point] = []
    var failed = false
    func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?, qualifiedName: String?, attributes a: [String:String]) {
        guard ["trkpt","rtept","wpt"].contains(elementName) else { return }
        guard points.count < 5000, let lat = Double(a["lat"] ?? ""), let lon = Double(a["lon"] ?? ""), lat.isFinite, lon.isFinite, abs(lat) <= 90, abs(lon) <= 180 else {
            failed = true
            parser.abortParsing()
            return
        }
        points.append(Point(latitude: lat, longitude: lon))
    }
}

final class Studio: UIViewController, MKMapViewDelegate, UISearchBarDelegate, UIDocumentPickerDelegate {
    let map = MKMapView()
    let search = UISearchBar()
    let label = UILabel()
    let info = UILabel()
    let play = UIButton(type: .system)
    let speed = UISegmentedControl(items: ["5", "20", "50", "90", "150"])
    let slider = UISlider()
    let panel = UIVisualEffectView(effect: UIBlurEffect(style: .systemChromeMaterial))
    let pad = UIView()
    let knob = UIView()
    let marker = MKPointAnnotation()
    var pendingPin: MKPointAnnotation? {
        didSet { if let previous = oldValue {map.removeAnnotation(previous)} }
    }
    override func viewDidAppear(_ animated:Bool) {
        super.viewDidAppear(animated)
        pendingPin = nil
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
    var speedMps: Double { [5.0,20,50,90,150][speed.selectedSegmentIndex] / 3.6 }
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
        let press = UILongPressGestureRecognizer(target:self,action:#selector(drop(_:)))
        press.minimumPressDuration = 0.48
        map.addGestureRecognizer(press)
        let title = UILabel()
        title.text = "GHOST"
        title.font = .systemFont(ofSize:19,weight:.bold)
        title.setContentCompressionResistancePriority(.required, for:.horizontal)
        search.placeholder = "Search Apple Maps"
        search.searchBarStyle = .minimal
        search.delegate = self
        search.returnKeyType = .search
        let more = icon("ellipsis.circle","More"){ [weak self] in self?.menu() }
        let top = UIVisualEffectView(effect:UIBlurEffect(style:.systemChromeMaterial))
        let bar = stack([title,search,more])
        bar.spacing = 1
        top.contentView.addSubview(bar)
        top.layer.cornerRadius = 22
        top.clipsToBounds = true
        panel.layer.cornerRadius = 26
        panel.clipsToBounds = true
        label.font = .monospacedDigitSystemFont(ofSize:17,weight:.semibold)
        label.minimumScaleFactor = 0.65
        label.adjustsFontSizeToFitWidth = true
        info.font = .systemFont(ofSize:13,weight:.medium)
        info.textColor = .secondaryLabel
        info.adjustsFontSizeToFitWidth = true
        info.minimumScaleFactor = 0.7
        let star = icon("bookmark","Save route"){ [weak self] in self?.save() }
        let fitButton = icon("arrow.up.left.and.arrow.down.right","Fit route"){ [weak self] in self?.fit() }
        let heading = stack([label,star,fitButton])
        label.setContentHuggingPriority(.defaultLow,for:.horizontal)
        card.axis = .vertical
        card.spacing = 3
        speed.selectedSegmentIndex = 1
        speed.accessibilityLabel = "Speed in kilometres per hour"
        slider.addTarget(self,action:#selector(scrub),for:.valueChanged)
        slider.accessibilityLabel = "Route progress"
        play.setImage(UIImage(systemName:"play.fill"),for:.normal)
        play.accessibilityLabel = "Play or pause preview"
        play.addTarget(self,action:#selector(toggle),for:.touchUpInside)
        play.widthAnchor.constraint(equalToConstant:40).isActive = true
        let units = UILabel()
        units.text = "km/h"
        units.font = .systemFont(ofSize:12)
        units.setContentCompressionResistancePriority(.required,for:.horizontal)
        let row = stack([play,speed,units])
        [heading,info,slider,row].forEach { card.addArrangedSubview($0) }
        panel.contentView.addSubview(card)
        pad.backgroundColor = .secondarySystemBackground.withAlphaComponent(0.93)
        pad.layer.cornerRadius = 38
        knob.backgroundColor = .systemBlue
        knob.frame = CGRect(x:23,y:23,width:30,height:30)
        knob.layer.cornerRadius = 15
        pad.addSubview(knob)
        pad.addGestureRecognizer(UIPanGestureRecognizer(target:self,action:#selector(steer(_:))))
        pad.accessibilityLabel = "Drag to steer the preview"
        for v in [top,panel,pad] { view.addSubview(v);v.translatesAutoresizingMaskIntoConstraints = false }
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
            card.topAnchor.constraint(equalTo:panel.topAnchor,constant:5),
            card.bottomAnchor.constraint(equalTo:panel.bottomAnchor,constant:-13),
            pad.widthAnchor.constraint(equalToConstant:76),pad.heightAnchor.constraint(equalToConstant:76),
            pad.leadingAnchor.constraint(equalTo:panel.leadingAnchor,constant:3),
            pad.bottomAnchor.constraint(equalTo:panel.topAnchor,constant:-12)
        ])
        map.setRegion(MKCoordinateRegion(center:Point(latitude:45.5017,longitude:-73.5673),latitudinalMeters:4000,longitudinalMeters:4000),animated:false)
        if let d = defaults.data(forKey:"library"),let items = try? JSONDecoder().decode([Trip].self,from:d){ library = items }
        if let d = defaults.data(forKey:"current"),let item = try? JSONDecoder().decode(Trip.self,from:d){ replace(item.points);fit() } else { update() }
        NotificationCenter.default.addObserver(self,selector:#selector(pause),name:UIApplication.willResignActiveNotification,object:nil)
        timer = Timer.scheduledTimer(withTimeInterval:0.05,repeats:true){ [weak self] _ in self?.tick() }
    }
    func menuSheet(_ title:String,_ text:String? = nil) -> UIAlertController {
        pause()
        let a = UIAlertController(title:title,message:text,preferredStyle:.actionSheet)
        a.addAction(UIAlertAction(title:"Cancel",style:.cancel){ [weak self] _ in self?.pendingPin = nil })
        a.popoverPresentationController?.sourceView = panel
        a.popoverPresentationController?.sourceRect = panel.bounds
        return a
    }
    func item(_ a:UIAlertController,_ title:String,_ action:@escaping ()->Void) {
        a.addAction(UIAlertAction(title:title,style:.default){[weak self] _ in self?.pendingPin = nil;action()})
    }
    func alert(_ message:String){
        let a = UIAlertController(title:"GHOST",message:message,preferredStyle:.alert)
        a.addAction(UIAlertAction(title:"OK",style:.default))
        present(a,animated:true)
    }
    @objc func drop(_ g:UILongPressGestureRecognizer){
        guard g.state == .began else {return}
        search.resignFirstResponder()
        let p = map.convert(g.location(in:map),toCoordinateFrom:map)
        if CLLocationCoordinate2DIsValid(p){choose(p)}
    }
    func choose(_ p:Point){
        let preview = MKPointAnnotation()
        preview.coordinate = p
        map.addAnnotation(preview)
        let a = menuSheet("Dropped pin",format(p)+"\nOnly the GHOST preview will change.")
        pendingPin = preview
        item(a,"Set location"){ self.replace([p]);self.map.setCenter(p,animated:true) }
        if gps.count < 5000 { item(a,"Add route stop"){self.replace(self.gps+[p])} }
        item(a,"Save pin"){self.save([p])}
        item(a,"Copy coordinates"){UIPasteboard.general.string = self.format(p)}
        present(a,animated:true)
    }
    func searchBarSearchButtonClicked(_ searchBar:UISearchBar){
        searchBar.resignFirstResponder()
        request?.cancel()
        guard let q = searchBar.text,!q.isEmpty else {return}
        let v = q.split(separator:",").compactMap { Double($0.trimmingCharacters(in:.whitespaces)) }
        if v.count == 2,abs(v[0])<=90,abs(v[1])<=180 { focus(Point(latitude:v[0],longitude:v[1]));return }
        let r = MKLocalSearch.Request()
        r.naturalLanguageQuery = q
        r.region = map.region
        let task = MKLocalSearch(request:r)
        request = task
        task.start { [weak self,weak task] response,_ in
            guard let self = self, self.request === task else {return}
            guard let results = response?.mapItems,!results.isEmpty else {self.alert("No match. Check your connection or enter latitude, longitude.");return}
            let a = self.menuSheet("Search results")
            for m in results.prefix(6) {
                self.item(a,m.placemark.title ?? m.name ?? "Place"){ self.focus(m.placemark.coordinate) }
            }
            self.present(a,animated:true)
        }
    }
    func focus(_ p:Point){
        map.setRegion(MKCoordinateRegion(center:p,latitudinalMeters:1200,longitudinalMeters:1200),animated:false)
        choose(p)
    }
    func menu(){
        let a = menuSheet("Route studio","Playback is local and pauses in the background.")
        item(a,"Saved places & routes"){self.saved()}
        item(a,"Undo last stop"){if !self.gps.isEmpty {self.replace(Array(self.gps.dropLast()))}}
        item(a,"Restart"){self.progress = 0;self.manual = nil;self.update()}
        item(a,repeatRoute ? "Turn loop off":"Loop route"){self.repeatRoute.toggle();self.update()}
        item(a,map.mapType == .standard ? "Satellite with labels":"Standard map"){self.map.mapType = self.map.mapType == .standard ? .hybrid : .standard}
        item(a,"Import GPX"){let d = UIDocumentPickerViewController(forOpeningContentTypes:[.data],asCopy:true);d.delegate = self;self.present(d,animated:true)}
        item(a,"Share GPX"){self.exportGPX()}
        a.addAction(UIAlertAction(title:"Clear route",style:.destructive){_ in self.replace([])})
        present(a,animated:true)
    }
    func save(_ explicit:[Point]? = nil){
        let ps = explicit ?? gps
        guard !ps.isEmpty else {alert("Hold the map to choose a pin first.");return}
        let a = UIAlertController(title:"Save to library",message:nil,preferredStyle:.alert)
        a.addTextField { $0.placeholder = "Name" }
        a.addAction(UIAlertAction(title:"Cancel",style:.cancel){ [weak self] _ in self?.pendingPin = nil })
        a.addAction(UIAlertAction(title:"Save",style:.default){[weak a] _ in
            let s = a?.textFields?.first?.text ?? ""
            self.library.insert(Trip(s.isEmpty ? self.format(ps[0]):String(s.prefix(60)),ps),at:0)
            self.persist()
        })
        present(a,animated:true)
    }
    func persist(){defaults.set(try? JSONEncoder().encode(library),forKey:"library")}
    func saved(){
        if library.isEmpty {alert("Bookmark a route or a pin to find it here.");return}
        let a = menuSheet("Library")
        for (i,t) in library.enumerated(){
            item(a,t.name){
                let b = self.menuSheet(t.name)
                self.item(b,"Open"){self.replace(t.points);self.fit()}
                b.addAction(UIAlertAction(title:"Delete",style:.destructive){_ in self.library.remove(at:i);self.persist()})
                self.present(b,animated:true)
            }
        }
        present(a,animated:true)
    }
    func replace(_ ps:[Point]){
        pause()
        gps = ps
        progress = 0
        manual = nil
        lengths = [0]
        for (p,q) in zip(ps,ps.dropFirst()){
            let d = CLLocation(latitude:p.latitude,longitude:p.longitude).distance(from:CLLocation(latitude:q.latitude,longitude:q.longitude))
            lengths.append(total+d)
        }
        defaults.set(try? JSONEncoder().encode(Trip("",ps)),forKey:"current")
        map.removeOverlays(map.overlays)
        map.removeAnnotations(map.annotations)
        if ps.count>1 {map.addOverlay(MKPolyline(coordinates:ps,count:ps.count))}
        if let last = ps.last,ps.count>1 {let p = MKPointAnnotation();p.coordinate = last;p.title = "Finish";map.addAnnotation(p)}
        if let first = ps.first {marker.coordinate = first;marker.title = "Preview";map.addAnnotation(marker)}
        update()
    }
    func fit(){
        if let line = map.overlays.first {
            var rect = line.boundingMapRect
            if rect.size.width<100 {rect = rect.insetBy(dx:-100,dy:0)}
            if rect.size.height<100 {rect = rect.insetBy(dx:0,dy:-100)}
            map.setVisibleMapRect(rect,edgePadding:UIEdgeInsets(top:125,left:46,bottom:265,right:46),animated:true)
        } else if let p = gps.first {map.setRegion(MKCoordinateRegion(center:p,latitudinalMeters:1000,longitudinalMeters:1000),animated:true)}
    }
    func mapView(_ mapView:MKMapView,rendererFor overlay:MKOverlay)->MKOverlayRenderer {
        guard let line = overlay as? MKPolyline else {return MKOverlayRenderer(overlay:overlay)}
        let r = MKPolylineRenderer(polyline:line)
        r.strokeColor = .systemBlue
        r.lineWidth = 5
        return r
    }
    func location(_ m:Double)->Point?{
        if m>=total {return gps.last}
        var a = 0,b = gps.count-1
        while b-a>1 {let k = (a+b)/2;if lengths[k]<=m {a = k}else{b = k}}
        let t = (m-lengths[a])/max(lengths[b]-lengths[a],0.000001)
        let p = gps[a],q = gps[b]
        let dx = (q.longitude-p.longitude+540).truncatingRemainder(dividingBy:360)-180
        return Point(latitude:p.latitude+(q.latitude-p.latitude)*t,longitude:(p.longitude+dx*t+540).truncatingRemainder(dividingBy:360)-180)
    }
    @objc func pause(){running = false;steering = .zero;knob.transform = .identity;update()}
    @objc func scrub(){running = false;manual = nil;progress = Double(slider.value)*total;update()}
    @objc func toggle(){
        guard total>0 else {alert("Hold the map and add at least two distinct route stops.");return}
        manual = nil
        if progress>=total {progress = 0}
        running.toggle()
        tickTime = CACurrentMediaTime()
        update()
    }
    @objc func steer(_ g:UIPanGestureRecognizer){
        switch g.state {
        case .began,.changed:
            if gps.isEmpty {replace([map.centerCoordinate])}
            running = false
            manual = current
            let v = g.translation(in:pad),n = max(22,hypot(v.x,v.y))
            steering = CGPoint(x:v.x/n,y:v.y/n)
            knob.transform = CGAffineTransform(translationX:22*steering.x,y:22*steering.y)
        default:
            let p = current
            manual = nil
            pause()
            choose(p)
        }
    }
    func tick(){
        let t = CACurrentMediaTime(),step = min(t-tickTime,0.25)*speedMps
        tickTime = t
        if running {
            progress += step
            if progress>=total {progress = repeatRoute ? progress.truncatingRemainder(dividingBy:total):total;running = repeatRoute}
        }else if steering != .zero,let p = manual {
            let lat = min(85.05,max(-85.05,p.latitude-Double(steering.y)*step/111195))
            let lon = p.longitude+Double(steering.x)*step/(111195*cos(lat*Double.pi/180))
            manual = Point(latitude:lat,longitude:(lon+540).truncatingRemainder(dividingBy:360)-180)
            map.setCenter(current,animated:false)
        }else{return}
        update()
    }
    func update(){
        label.text = gps.isEmpty ? "Hold map to drop a pin":format(current)
        info.text = "Preview only  ·  \(gps.count) stops  ·  "+String(format:"%.2f km",total/1000)+(repeatRoute ? "  ·  Loop":"")
        if !gps.isEmpty {marker.coordinate = current}
        if !slider.isTracking {slider.value = total>0 ? Float(progress/total):0}
        play.setImage(UIImage(systemName:running ? "pause.fill":"play.fill"),for:.normal)
    }
    func documentPicker(_ controller:UIDocumentPickerViewController,didPickDocumentsAt urls:[URL]){
        guard let url = urls.first,let size = try? url.resourceValues(forKeys:[.fileSizeKey]).fileSize,size<=4000000,let data = try? Data(contentsOf:url),let s = String(data:data,encoding:.utf8),!s.uppercased().contains("<!DOCTYPE") else {alert("Choose a UTF-8 GPX file under 4 MB.");return}
        let parser = XMLParser(data:data),reader = GPXReader()
        parser.delegate = reader
        parser.shouldResolveExternalEntities = false
        parser.shouldProcessNamespaces = true
        guard parser.parse(),!reader.failed,!reader.points.isEmpty else {alert("Invalid GPX. Use up to 5,000 points.");return}
        replace(reader.points)
        fit()
    }
    func exportGPX(){
        guard !gps.isEmpty else {alert("Add a pin first.");return}
        let body = gps.map { "<trkpt lat=\"\($0.latitude)\" lon=\"\($0.longitude)\"/>" }.joined(separator:"\n")
        let xml = "<gpx version=\"1.1\" creator=\"GHOST\" xmlns=\"http://www.topografix.com/GPX/1/1\"><trk><trkseg>"+body+"</trkseg></trk></gpx>"
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("GHOST.gpx")
        do {try xml.write(to:url,atomically:true,encoding:.utf8)}catch{alert("Export failed.");return}
        let a = UIActivityViewController(activityItems:[url],applicationActivities:nil)
        a.popoverPresentationController?.sourceView = panel
        present(a,animated:true)
    }
}
