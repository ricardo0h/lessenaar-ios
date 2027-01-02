import SwiftUI
import UIKit
import WebKit

/// De gepubliceerde Lessenaar in een WKWebView, met Web MIDI via CoreMIDI (polyfill + MIDIBridge).
/// Updates komen van de site zelf: mergen naar main in piano-practice-tracker blijft live, zonder nieuwe build.
final class WebViewController: UIViewController, WKNavigationDelegate, WKUIDelegate, WKDownloadDelegate,
    UIGestureRecognizerDelegate {
    static let startURL = URL(string: "https://ricardo0h.github.io/lessenaar/")!
    static let appHost = "ricardo0h.github.io"

    private var webView: WKWebView!
    private let bridge = MIDIBridge()
    private let scanner = BladmuziekScanner()
    private var seq = 0
    private var pageWantsMidi = false
    private var downloadURLs: [ObjectIdentifier: URL] = [:]
    /// Wake locks die de pagina vasthoudt (wake-lock.js); zolang er één is, gaat het scherm niet uit.
    private var wakeLocks: Set<Int> = [] {
        didSet {
            let on = !wakeLocks.isEmpty
            UIApplication.shared.isIdleTimerDisabled = on
            Meting.shared.screenOn = on
        }
    }
    // Terugval op de laatste goede versie (#8), zie Terugval.swift en Resources/terugval.js.
    /// netwerk: de site zelf. terugval: de bewaarde kopie (GitHub dicht). gestopt: een kopie is weggehaald en de pagina
    /// is leeg (about:blank), tot Ricardo "Opnieuw proberen" kiest; in die stand start niets vanzelf.
    private enum Modus { case netwerk, terugval, gestopt }
    private var modus = Modus.netwerk
    private var content: WKUserContentController!
    private var keuze: UIView?               // "Lessenaar laadt niet" met de keuze
    private var keuzeUitWachten = false      // getoond omdat het laden te lang duurde: weg zodra de pagina er is
    private var balk: UIView!                // bovenin in terugvalmodus
    private var balkLabel: UILabel!
    private var webTopZonderBalk: NSLayoutConstraint!
    private var webTopMetBalk: NSLayoutConstraint!
    private var laadTimer: Timer?
    private var peilTimer: Timer?
    private var finishedAt: Date?
    private var laadtKopie = false
    private var huidige: WKNavigation?       // de laatste navigatie die de schil zelf startte
    private let vervangen = NSHashTable<WKNavigation>.weakObjects()   // callbacks hiervan zijn te laat: negeren
    private var naarNetwerk: WKNavigation?   // about:blank om een kopie weg te halen vóór de nieuwe versie laadt
    private var laadOpnieuw = false          // laadTimer liep toen de app naar de achtergrond ging
    private var peilOpnieuw = false          // peilTimer liep toen de app naar de achtergrond ging
    private var foutGetoond = false
    private lazy var terugvalJS = Terugval.context()
    private var bewaren: Task<Void, Never>?
    private static let laadMs = 20000          // zonder didFinish na 20 s: keuze tonen (het laden gaat door)
    private static let peilTotMs = 125000      // na didFinish hooguit zo lang peilen (terugval.js wacht tot 120 s)

    /// Kenmerk achter de user agent: `Lessenaar-iOS/<versie> (iPhone)` of `(iPad)`. De webapp leest dit precies zo
    /// (#127, ADR-8): de iPhone is een tweede apparaat dat alleen sessies toevoegt. Op de iPad zegt de standaard-UA van
    /// WKWebView "Macintosh", dus het apparaat staat er expliciet in. Niet veranderen zonder de webkant (tests/useragent.test.mjs).
    static func userAgentMark() -> String {
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0"
        let device = UIDevice.current.userInterfaceIdiom == .phone ? "iPhone" : "iPad"
        return "Lessenaar-iOS/" + version + " (" + device + ")"
    }

    override func loadView() {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .default()   // blijvende opslag (IndexedDB) per app
        config.allowsInlineMediaPlayback = true
        config.mediaTypesRequiringUserActionForPlayback = []
        config.applicationNameForUserAgent = Self.userAgentMark()
        let content = WKUserContentController()
        content.add(WeakHandler(self), name: "lessenaarMidi")
        content.add(WeakHandler(self), name: "lessenaarWake")
        content.add(WeakHandler(self), name: "lessenaarSchil")
        config.userContentController = content
        self.content = content
        installScripts(pdfjs: [])

        webView = WKWebView(frame: .zero, configuration: config)
        webView.navigationDelegate = self
        webView.uiDelegate = self
        webView.allowsBackForwardNavigationGestures = false
        webView.scrollView.contentInsetAdjustmentBehavior = .never   // de pagina regelt de safe area zelf (viewport-fit=cover)
        webView.isOpaque = false
        webView.backgroundColor = UIColor(red: 0x16 / 255, green: 0x18 / 255, blue: 0x1A / 255, alpha: 1)
        // Web Inspector alleen in een ontwikkelbuild: in een Release-build (TestFlight) zou een gekoppelde Mac anders de
        // opslag van de pagina kunnen uitlezen (tests/inspecteerbaar.test.mjs).
        #if DEBUG
        if #available(iOS 16.4, *) { webView.isInspectable = true }
        #endif

        let press = UILongPressGestureRecognizer(target: self, action: #selector(openMeting(_:)))
        press.numberOfTouchesRequired = 3
        press.minimumPressDuration = 0.8
        press.cancelsTouchesInView = false
        press.delegate = self
        webView.addGestureRecognizer(press)

        // Boven en onder loopt de pagina door tot de rand (de pagina regelt die safe area zelf). Links en rechts houdt de
        // schil de safe area vrij: op een iPhone met notch of Dynamic Island in liggende stand valt de pagina daar anders
        // onder. Op de iPad is die rand 0, daar verandert niets.
        let container = UIView()
        container.backgroundColor = webView.backgroundColor
        webView.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(webView)
        balk = makeBalk()
        balk.isHidden = true
        container.addSubview(balk)
        webTopZonderBalk = webView.topAnchor.constraint(equalTo: container.topAnchor)
        webTopMetBalk = webView.topAnchor.constraint(equalTo: balk.bottomAnchor)
        NSLayoutConstraint.activate([
            balk.topAnchor.constraint(equalTo: container.safeAreaLayoutGuide.topAnchor),
            balk.leadingAnchor.constraint(equalTo: container.safeAreaLayoutGuide.leadingAnchor),
            balk.trailingAnchor.constraint(equalTo: container.safeAreaLayoutGuide.trailingAnchor),
            webTopZonderBalk,
            webView.bottomAnchor.constraint(equalTo: container.bottomAnchor),
            webView.leadingAnchor.constraint(equalTo: container.safeAreaLayoutGuide.leadingAnchor),
            webView.trailingAnchor.constraint(equalTo: container.safeAreaLayoutGuide.trailingAnchor),
        ])
        view = container
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        bridge.onSources = { [weak self] sources, destinations in
            Meting.shared.sources = sources
            Meting.shared.destinations = destinations
            self?.call("ports", Self.json(sources) + "," + Self.json(destinations))
        }
        bridge.onPacket = { [weak self] id, bytes, hostTime in
            guard let self, self.pageWantsMidi else { return }
            self.seq += 1
            Meting.shared.sent(seq: self.seq, source: id, bytes: bytes, hostTime: hostTime)
            let age = String(format: "%.2f", Meting.ageMs(hostTime))
            self.call("packet", "\(id),[\(bytes.map(String.init).joined(separator: ","))],\(self.seq),\(age)")
        }
        // Naar de achtergrond: alle locks los, ook als het "uit"-bericht van de pagina niet meer aankomt.
        // Lessenaar vraagt bij terugkomst zelf een nieuwe lock (visibilitychange).
        NotificationCenter.default.addObserver(self, selector: #selector(didEnterBackground),
                                               name: UIApplication.didEnterBackgroundNotification, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(didBecomeActive),
                                               name: UIApplication.didBecomeActiveNotification, object: nil)
        Terugval.opruimen()
        BladmuziekScanner.cleanTemp()
        laadNetwerk()
    }

    @objc private func didEnterBackground() {
        wakeLocks = []
        bridge.stopAll()   // niets blijft doorspelen op de piano als de app weg is
        // Op de achtergrond staat de pagina stil: die tijd telt niet mee voor "laadt niet" (#8).
        if laadTimer?.isValid == true { laadTimer?.invalidate(); laadOpnieuw = true }
        if peilTimer?.isValid == true { peilTimer?.invalidate(); peilOpnieuw = true }
    }

    @objc private func didBecomeActive() {
        if laadOpnieuw { laadOpnieuw = false; startLaadTimer() }
        if peilOpnieuw, finishedAt != nil { peilOpnieuw = false; finishedAt = Date(); startPeilTimer() }
    }

    private func call(_ function: String, _ arguments: String) {
        webView.evaluateJavaScript("window.__lessenaarMidi&&window.__lessenaarMidi.\(function)(\(arguments))", completionHandler: nil)
    }

    private static func json<T: Encodable>(_ value: T) -> String {
        (try? String(data: JSONEncoder().encode(value), encoding: .utf8)) ?? "[]"
    }

    fileprivate func received(_ message: WKScriptMessage) {
        guard let body = message.body as? [String: Any], let type = body["type"] as? String else { return }
        if message.name == "lessenaarSchil" {
            // Alleen de eigen pagina (hoofdframe, eigen host) mag de scanner openen, geen iframe van buiten.
            guard type == "scan", let id = body["id"] as? Int else { return }
            guard message.frameInfo.isMainFrame, message.frameInfo.securityOrigin.host == Self.appHost else {
                answerScan(id, .fout("niet toegestaan"))
                return
            }
            startScan(naam: body["naam"] as? String ?? "") { [weak self] uitkomst in self?.answerScan(id, uitkomst) }
            return
        }
        switch type {
        case "wake":
            guard let id = body["id"] as? Int else { return }
            if body["on"] as? Bool == true { wakeLocks.insert(id) } else { wakeLocks.remove(id) }
        case "request":
            pageWantsMidi = true
            bridge.start()
        case "ack":
            if let seq = body["seq"] as? Int { Meting.shared.ack(seq: seq, notes: body["notes"] as? Int ?? 0) }
        case "send":
            guard pageWantsMidi, let id = (body["id"] as? String).flatMap({ Int32($0) }),
                  let data = body["data"] as? [NSNumber] else { return }
            let bytes = data.map { UInt8(truncatingIfNeeded: $0.intValue) }
            let delay = (body["delay"] as? NSNumber)?.doubleValue ?? 0
            Meting.shared.sentOut(ok: bridge.send(to: id, bytes: bytes, delayMs: delay))
        case "clear":
            if let id = (body["id"] as? String).flatMap({ Int32($0) }) { bridge.clear(id) }
        default:
            break
        }
    }

    // MARK: bladmuziek scannen (#8)

    private func startScan(naam: String, finish: @escaping (BladmuziekScanner.Uitkomst) -> Void) {
        guard presentedViewController == nil else { finish(.fout("bezig")); return }
        scanner.start(from: self, naam: naam, finish: finish)
    }

    /// Antwoord naar schil.js. Was de pagina intussen herladen, dan negeert die het (onbekende id).
    private func answerScan(_ id: Int, _ uitkomst: BladmuziekScanner.Uitkomst) {
        let js: String
        switch uitkomst {
        case let .bewaard(naam, paginas):
            js = "done(\(id),{bewaard:true,naam:\(Self.jsString(naam)),paginas:\(paginas)})"
        case let .gestopt(paginas):
            js = "done(\(id),{bewaard:false,paginas:\(paginas)})"
        case let .fout(reden):
            js = "fail(\(id),\(Self.jsString(reden)))"
        }
        webView.evaluateJavaScript("window.__lessenaarSchil&&window.__lessenaarSchil.\(js)", completionHandler: nil)
    }

    private static func jsString(_ value: String) -> String {
        (try? String(data: JSONEncoder().encode([value]), encoding: .utf8)).map { String($0.dropFirst().dropLast()) } ?? "\"\""
    }

    /// Ingang op het meetscherm, zolang de webapp nog geen knop heeft.
    private func scanFromMeting() {
        startScan(naam: "") { [weak self] uitkomst in
            let text: String
            switch uitkomst {
            case let .bewaard(naam, paginas): text = "Bewaard: \(naam) (\(paginas) \(paginas == 1 ? "pagina" : "pagina's"))."
            case .gestopt: text = "Niet bewaard."
            case let .fout(reden): text = reden == "bezig" ? "Er loopt al een scan." : reden
            }
            let alert = UIAlertController(title: "Bladmuziek scannen", message: text, preferredStyle: .alert)
            alert.addAction(UIAlertAction(title: "OK", style: .default))
            self?.presentOr(alert) {}
        }
    }

    // MARK: meetscherm

    @objc private func openMeting(_ gesture: UILongPressGestureRecognizer) {
        guard gesture.state == .began, presentedViewController == nil else { return }
        let view = MetingView(close: { [weak self] in self?.dismiss(animated: true) },
                              testNote: { [weak self] in self?.testNote() },
                              scan: { [weak self] in self?.dismiss(animated: true) { self?.scanFromMeting() } })
        let host = UIHostingController(rootView: view)
        present(host, animated: true)
    }

    /// Meetscherm → "Testnoot": middelste C kort naar elke bestemming, de noot-uit via een tijdstempel 400 ms later.
    /// Zo is MIDI-uit te controleren zonder dat de webapp `outputs` gebruikt.
    private func testNote() {
        for destination in bridge.destinations {
            let on = bridge.send(to: destination.id, bytes: [0x90, 60, 90], delayMs: 0)
            let off = bridge.send(to: destination.id, bytes: [0x80, 60, 0], delayMs: 400)
            Meting.shared.sentOut(ok: on && off)
        }
    }

    func gestureRecognizer(_ g: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool { true }

    // MARK: navigatie

    private func teLaat(_ navigation: WKNavigation?) -> Bool {
        guard let navigation else { return false }
        return vervangen.contains(navigation)
    }

    /// Elke load van de schil zelf: de vorige navigatie telt niet meer (late callbacks daarvan worden genegeerd).
    private func volg(_ navigation: WKNavigation?) {
        if let huidige { vervangen.add(huidige) }
        huidige = navigation
    }

    func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) {
        if teLaat(navigation) { return }
        pageWantsMidi = false   // nieuwe pagina: wacht tot die zelf om MIDI vraagt
        bridge.stopAll()        // wat de vorige pagina nog had ingepland, speelt niet meer
        wakeLocks = []          // en de locks van de vorige pagina gelden niet meer
        Meting.shared.pageReloaded()
        peilTimer?.invalidate()
        peilOpnieuw = false
        finishedAt = nil
        laadtKopie = false
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        if teLaat(navigation) { return }
        if leegKlaar(navigation) { return }
        laadTimer?.invalidate()
        laadOpnieuw = false
        guard modus != .gestopt, webView.url?.host == Self.appHost else { return }   // about:blank na een gestopte kopie
        if keuzeUitWachten { verbergKeuze() }
        finishedAt = Date()
        peil()
        startPeilTimer()
    }

    private func startPeilTimer() {
        peilTimer?.invalidate()
        peilOpnieuw = false
        peilTimer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.peil() }
        }
    }

    /// De kopie is weg (about:blank geladen of mislukt): nu pas de regel eraf en de nieuwe versie laden.
    private func leegKlaar(_ navigation: WKNavigation?) -> Bool {
        guard let naarNetwerk, let navigation, navigation === naarNetwerk else { return false }
        self.naarNetwerk = nil
        laadNetwerkNu()
        return true
    }

    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
                 decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        if action.shouldPerformDownload { decisionHandler(.download); return }
        guard let url = action.request.url else { decisionHandler(.cancel); return }
        // Terugvalmodus: de pagina mag niet stil naar de nieuwe versie op het netwerk gaan (herladen, ander pad).
        // Alleen een #-sprong binnen dezelfde pagina mag; anders opnieuw de bewaarde kopie.
        if modus == .terugval, action.targetFrame?.isMainFrame != false, url.host == Self.appHost, !laadtKopie {
            let zonderHash = { (u: URL?) -> String? in u.map { $0.absoluteString.components(separatedBy: "#")[0] } }
            if action.navigationType != .reload, zonderHash(url) == zonderHash(webView.url) {
                decisionHandler(.allow)
            } else {
                decisionHandler(.cancel)
                laadKopie()
            }
            return
        }
        // Gestopt (kopie weggehaald of onderweg naar de nieuwe versie): alleen het lege blad.
        if modus == .gestopt, action.targetFrame?.isMainFrame != false, url.scheme != "about" {
            decisionHandler(.cancel)
            return
        }
        let scheme = url.scheme ?? ""
        if ["blob", "data", "about"].contains(scheme) || url.host == Self.appHost {
            decisionHandler(.allow)
        } else if action.targetFrame?.isMainFrame == false {
            decisionHandler(.allow)   // iframes (bijv. een video) blijven in de pagina
        } else {
            UIApplication.shared.open(url)   // links naar buiten (cursus, GitHub) in Safari
            decisionHandler(.cancel)
        }
    }

    func webView(_ webView: WKWebView, decidePolicyFor response: WKNavigationResponse,
                 decisionHandler: @escaping (WKNavigationResponsePolicy) -> Void) {
        // De site gaf een fout (bijv. 404 of 500): niet de foutpagina tonen, maar de keuze.
        if modus == .netwerk, response.isForMainFrame, let http = response.response as? HTTPURLResponse,
           http.url?.host == Self.appHost, !(200..<300).contains(http.statusCode) {
            decisionHandler(.cancel)
            laadTimer?.invalidate()
            foutGetoond = true
            toonKeuze("De site gaf fout \(http.statusCode).")
            return
        }
        decisionHandler(response.canShowMIMEType ? .allow : .download)
    }

    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
                 for action: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        if let url = action.request.url {
            if url.host == Self.appHost { if modus == .netwerk { volg(webView.load(action.request)) } } else if url.scheme == "http" || url.scheme == "https" { UIApplication.shared.open(url) }
            // blob:/data: in een nieuw venster niet laden: dan is de app weg en kun je niet terug
        }
        return nil
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        if teLaat(navigation) || leegKlaar(navigation) { return }
        laadtKopie = false
        let nsError = error as NSError
        // Door de schil zelf afgebroken (beleid: fout van de site al getoond, kopie opnieuw, download):
        // WebKitErrorFrameLoadInterruptedByPolicyChange. Geen netwerkfout.
        if nsError.domain == "WebKitErrorDomain", nsError.code == 102 { return }
        showOffline(error)
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        if teLaat(navigation) || leegKlaar(navigation) { return }
        if (error as NSError).code != NSURLErrorCancelled { showOffline(error) }
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        wakeLocks = []
        bridge.stopAll()
        switch modus {
        case .netwerk: volg(webView.reload())
        case .terugval: laadKopie()   // Ricardo koos de kopie; die opnieuw, nooit stil de nieuwe versie
        case .gestopt: if naarNetwerk != nil { naarNetwerk = nil; laadNetwerkNu() }   // anders: leeg laten, de keuze staat er
        }
    }

    private func showOffline(_ error: Error) {
        guard (error as NSError).code != NSURLErrorCancelled else { return }
        laadTimer?.invalidate()
        laadOpnieuw = false
        switch modus {
        case .terugval: stopTerugval("De bewaarde versie start niet (\(error.localizedDescription)).")
        case .netwerk: toonKeuze("Is er wifi? (\(error.localizedDescription))")
        case .gestopt: break
        }
    }

    // MARK: dialogen (alert/confirm/prompt doen in een WKWebView anders niets)

    func webView(_ webView: WKWebView, runJavaScriptAlertPanelWithMessage message: String,
                 initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping () -> Void) {
        let alert = UIAlertController(title: nil, message: message, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "OK", style: .default) { _ in completionHandler() })
        presentOr(alert) { completionHandler() }
    }

    func webView(_ webView: WKWebView, runJavaScriptConfirmPanelWithMessage message: String,
                 initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping (Bool) -> Void) {
        let alert = UIAlertController(title: nil, message: message, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "Annuleer", style: .cancel) { _ in completionHandler(false) })
        alert.addAction(UIAlertAction(title: "OK", style: .default) { _ in completionHandler(true) })
        presentOr(alert) { completionHandler(false) }
    }

    func webView(_ webView: WKWebView, runJavaScriptTextInputPanelWithPrompt prompt: String, defaultText: String?,
                 initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping (String?) -> Void) {
        let alert = UIAlertController(title: nil, message: prompt, preferredStyle: .alert)
        alert.addTextField { $0.text = defaultText }
        alert.addAction(UIAlertAction(title: "Annuleer", style: .cancel) { _ in completionHandler(nil) })
        alert.addAction(UIAlertAction(title: "OK", style: .default) { [weak alert] _ in completionHandler(alert?.textFields?.first?.text) })
        presentOr(alert) { completionHandler(nil) }
    }

    private func presentOr(_ controller: UIViewController, fallback: () -> Void) {
        if presentedViewController == nil { present(controller, animated: true) } else { fallback() }
    }

    // MARK: downloads (back-up, oefenlog, MIDI-export) → deelblad

    func webView(_ webView: WKWebView, navigationAction: WKNavigationAction, didBecome download: WKDownload) {
        download.delegate = self
    }

    func webView(_ webView: WKWebView, navigationResponse: WKNavigationResponse, didBecome download: WKDownload) {
        download.delegate = self
    }

    func download(_ download: WKDownload, decideDestinationUsing response: URLResponse, suggestedFilename: String,
                  completionHandler: @escaping (URL?) -> Void) {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let url = dir.appendingPathComponent(suggestedFilename.isEmpty ? "download" : suggestedFilename)
        downloadURLs[ObjectIdentifier(download)] = url
        completionHandler(url)
    }

    func downloadDidFinish(_ download: WKDownload) {
        guard let url = downloadURLs.removeValue(forKey: ObjectIdentifier(download)) else { return }
        let share = UIActivityViewController(activityItems: [url], applicationActivities: nil)
        share.completionWithItemsHandler = { _, _, _, _ in try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        share.popoverPresentationController?.sourceView = view
        share.popoverPresentationController?.sourceRect = CGRect(x: view.bounds.midX, y: view.bounds.midY, width: 1, height: 1)
        share.popoverPresentationController?.permittedArrowDirections = []
        present(share, animated: true)
    }

    func download(_ download: WKDownload, didFailWithError error: Error, resumeData: Data?) {
        downloadURLs.removeValue(forKey: ObjectIdentifier(download))
    }
}

/// WKUserContentController houdt zijn handler sterk vast; via deze tussenstap lekt de controller niet.
private final class WeakHandler: NSObject, WKScriptMessageHandler {
    weak var target: WebViewController?
    init(_ target: WebViewController) { self.target = target }
    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
        target?.received(message)
    }
}

struct WebContainer: UIViewControllerRepresentable {
    func makeUIViewController(context: Context) -> WebViewController { WebViewController() }
    func updateUIViewController(_ controller: WebViewController, context: Context) {}
}

// MARK: - Terugval op de laatste goede versie (#8)

extension WebViewController {
    /// Gewone scripts (altijd); in terugvalmodus ook pdf.js uit de kopie, zodat de oude versie zonder netwerk PDF's toont
    /// (Lessenaar slaat het laden over als `pdfjsLib`/`pdfjsWorker` er al zijn). terugval.js eerst: dat legt bij
    /// documentStart vast of deze opslag Lessenaar al kent, vóór de pagina zelf iets schrijft.
    private func installScripts(pdfjs: [String]) {
        content.removeAllUserScripts()
        for script in ["terugval", "midi-polyfill", "wake-lock", "schil"] {
            if let url = Bundle.main.url(forResource: script, withExtension: "js"),
               let source = try? String(contentsOf: url, encoding: .utf8) {
                content.addUserScript(WKUserScript(source: source, injectionTime: .atDocumentStart, forMainFrameOnly: true))
            }
        }
        for source in pdfjs {
            content.addUserScript(WKUserScript(source: source, injectionTime: .atDocumentStart, forMainFrameOnly: true))
        }
    }

    /// De nieuwe versie van het netwerk (normaal opstarten, "Opnieuw proberen", "Nieuwe versie proberen").
    /// Draaide er een kopie, dan eerst die weg (about:blank, met GitHub nog dicht) en pas daarna de regel eraf: anders
    /// draait de oude versie zonder regel door tot de nieuwe commit, en zonder wifi zelfs blijvend (review #11).
    private func laadNetwerk() {
        verbergKeuze()
        toonBalk(nil)
        peilTimer?.invalidate()
        laadTimer?.invalidate()
        finishedAt = nil
        if modus != .netwerk {
            modus = .gestopt
            let nav = webView.load(URLRequest(url: URL(string: "about:blank")!))
            volg(nav)
            naarNetwerk = nav
            if nav == nil {   // de kopie kon niet weg: dan de regel ook niet eraf
                naarNetwerk = nil
                toonKeuze("De vorige versie kon niet gestopt worden. Sluit de app en open hem opnieuw.", terugvalMag: false)
            }
            return
        }
        laadNetwerkNu()
    }

    private func laadNetwerkNu() {
        modus = .netwerk
        foutGetoond = false
        laadtKopie = false
        content.removeAllContentRuleLists()
        installScripts(pdfjs: [])
        startLaadTimer()
        volg(webView.load(URLRequest(url: Self.startURL)))
    }

    /// De bewaarde kopie, alleen na een keuze van Ricardo. Dezelfde URL en dus dezelfde origin en opslag; GitHub dicht.
    private func laadKopie() {
        guard let kopie = Terugval.lees() else {
            toonKeuze("Er is geen complete vorige versie bewaard.", terugvalMag: false)
            return
        }
        WKContentRuleListStore.default().compileContentRuleList(forIdentifier: "lessenaar-terugval",
                                                                encodedContentRuleList: Terugval.regels) { [weak self] list, error in
            Task { @MainActor in
                guard let self else { return }
                // Zonder de regel geen oude versie: die zou anders naar de data-repo kunnen schrijven.
                guard let list else {
                    self.toonKeuze("De vorige versie kan nu niet veilig starten (\(error?.localizedDescription ?? "regel voor GitHub")).",
                                   terugvalMag: false)
                    return
                }
                self.naarNetwerk = nil
                self.modus = .terugval
                self.foutGetoond = false
                self.verbergKeuze()
                self.content.removeAllContentRuleLists()
                self.content.add(list)
                self.installScripts(pdfjs: kopie.scripts)
                self.toonBalk(kopie.info)
                self.startLaadTimer()
                self.laadtKopie = true
                let response = HTTPURLResponse(url: Self.startURL, statusCode: 200, httpVersion: "HTTP/1.1",
                                               headerFields: ["Content-Type": "text/html; charset=utf-8"])!
                self.volg(self.webView.loadSimulatedRequest(URLRequest(url: Self.startURL), response: response, responseData: kopie.html))
            }
        }
    }

    /// De oude versie kan niet veilig draaien (andere opslag, bibliotheek gaat niet open): meteen weg, niets laten doen.
    private func stopTerugval(_ reden: String) {
        modus = .gestopt   // de regel blijft aan; niets start vanzelf opnieuw (ook niet na een gestopt WebContent-proces)
        peilTimer?.invalidate()
        laadTimer?.invalidate()
        laadtKopie = false
        webView.stopLoading()
        volg(webView.load(URLRequest(url: URL(string: "about:blank")!)))
        toonKeuze(reden + " Probeer de nieuwe versie opnieuw.", terugvalMag: false)
    }

    private func startLaadTimer() {
        laadTimer?.invalidate()
        finishedAt = nil
        laadTimer = Timer.scheduledTimer(withTimeInterval: Double(Self.laadMs) / 1000, repeats: false) { [weak self] _ in
            Task { @MainActor in
                guard let self, self.finishedAt == nil else { return }
                switch self.modus {
                case .terugval: self.stopTerugval("De bewaarde versie start niet.")
                case .netwerk:
                    self.toonKeuze("Lessenaar laadt niet binnen \(Self.laadMs / 1000) seconden.")
                    self.keuzeUitWachten = true
                case .gestopt: break
                }
            }
        }
    }

    /// Elke seconde na didFinish: wat vindt terugval.js van de pagina?
    private func peil() {
        guard let start = finishedAt, modus != .gestopt else { peilTimer?.invalidate(); return }
        let ms = Int(Date().timeIntervalSince(start) * 1000)
        let terugval = modus == .terugval
        guard ms <= Self.peilTotMs, let vraag = Terugval.vraag(terugvalJS, ms: ms, terugval: terugval) else {
            peilTimer?.invalidate()
            return
        }
        webView.evaluateJavaScript(vraag) { [weak self] result, _ in
            Task { @MainActor in self?.verwerk(result as? String, ms: ms, terugval: terugval) }
        }
    }

    private struct Oordeel: Decodable {
        var staat: String
        var reden: String
        var versie: String?
    }

    private func verwerk(_ json: String?, ms: Int, terugval: Bool) {
        guard finishedAt != nil, modus != .gestopt, terugval == (modus == .terugval) else { return }   // intussen iets anders geladen
        let oordeel = json.flatMap { try? JSONDecoder().decode(Oordeel.self, from: Data($0.utf8)) }
            ?? Oordeel(staat: ms >= 4000 ? "kapot" : "wacht", reden: "De pagina reageert niet.", versie: nil)
        Meting.shared.terugvalOordeel = oordeel.staat + (oordeel.reden.isEmpty ? "" : ": " + oordeel.reden)
        switch oordeel.staat {
        case "wacht":
            return
        case "goed":
            peilTimer?.invalidate()
            if !terugval, let versie = oordeel.versie { bewaarKopie(versie) }
        case "kapot":
            peilTimer?.invalidate()
            if terugval { stopTerugval(oordeel.reden) } else { toonKeuze(oordeel.reden) }
        default:   // "draait": werkt, maar niet goed genoeg om te bewaren; niets aanbieden
            peilTimer?.invalidate()
        }
    }

    private func bewaarKopie(_ versie: String) {
        bewaren?.cancel()
        let site = Self.startURL
        bewaren = Task {
            let ok = await Terugval.bewaar(versie: versie, site: site)
            await MainActor.run { Meting.shared.terugvalBewaard = ok ? nil : "Versie \(versie) kon niet bewaard worden." }
        }
    }

    // MARK: keuze en balk

    /// Nooit stil: Ricardo kiest zelf. "Vorige versie gebruiken" alleen als er een complete kopie is.
    private func toonKeuze(_ reden: String, terugvalMag: Bool = true) {
        verbergKeuze()
        let box = UIView()
        box.backgroundColor = .systemBackground
        let title = UILabel()
        title.text = "Lessenaar laadt niet"
        title.font = .preferredFont(forTextStyle: .title2)
        title.textAlignment = .center
        let label = UILabel()
        label.text = reden
        label.numberOfLines = 0
        label.textAlignment = .center
        label.font = .preferredFont(forTextStyle: .body)
        var config = UIButton.Configuration.borderedProminent()
        config.title = "Opnieuw proberen"
        config.buttonSize = .large
        let opnieuw = UIButton(configuration: config, primaryAction: UIAction { [weak self] _ in self?.laadNetwerk() })
        var views: [UIView] = [title, label, opnieuw]
        if terugvalMag, Terugval.lees() != nil, let info = Terugval.info() {
            var vorig = UIButton.Configuration.bordered()
            vorig.title = "Vorige versie gebruiken"
            vorig.buttonSize = .large
            views.append(UIButton(configuration: vorig, primaryAction: UIAction { [weak self] _ in self?.laadKopie() }))
            let uitleg = UILabel()
            uitleg.text = "Versie \(info.versie), bewaard \(Self.datum(info.bewaardOp)). Je bibliotheek blijft dezelfde. "
                + "Zolang je deze versie gebruikt, gaat er niets naar GitHub (geen sync, back-up of melding); "
                + "dat doet de nieuwe versie weer."
            uitleg.numberOfLines = 0
            uitleg.textAlignment = .center
            uitleg.font = .preferredFont(forTextStyle: .footnote)
            uitleg.textColor = .secondaryLabel
            views.append(uitleg)
        }
        let stack = UIStackView(arrangedSubviews: views)
        stack.axis = .vertical
        stack.spacing = 20
        stack.alignment = .center
        stack.translatesAutoresizingMaskIntoConstraints = false
        box.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.centerXAnchor.constraint(equalTo: box.centerXAnchor),
            stack.centerYAnchor.constraint(equalTo: box.centerYAnchor),
            stack.widthAnchor.constraint(lessThanOrEqualTo: box.safeAreaLayoutGuide.widthAnchor, constant: -48),
            stack.widthAnchor.constraint(lessThanOrEqualToConstant: 520),
        ])
        box.frame = view.bounds
        box.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        view.addSubview(box)
        keuze = box
        keuzeUitWachten = false
    }

    private func verbergKeuze() {
        keuze?.removeFromSuperview()
        keuze = nil
        keuzeUitWachten = false
    }

    private static func datum(_ date: Date) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "nl_NL")
        f.dateFormat = "d MMM 'om' HH:mm"
        return f.string(from: date)
    }

    private func makeBalk() -> UIView {
        let bar = UIView()
        bar.backgroundColor = .systemYellow
        bar.translatesAutoresizingMaskIntoConstraints = false
        let label = UILabel()
        label.font = .preferredFont(forTextStyle: .subheadline)
        label.textColor = .black
        label.numberOfLines = 0
        balkLabel = label
        var config = UIButton.Configuration.filled()
        config.title = "Nieuwe versie proberen"
        config.baseBackgroundColor = .black
        config.baseForegroundColor = .white
        let button = UIButton(configuration: config, primaryAction: UIAction { [weak self] _ in self?.laadNetwerk() })
        button.setContentHuggingPriority(.required, for: .horizontal)
        button.setContentCompressionResistancePriority(.required, for: .horizontal)
        let stack = UIStackView(arrangedSubviews: [label, button])
        stack.spacing = 12
        stack.alignment = .center
        stack.translatesAutoresizingMaskIntoConstraints = false
        bar.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: bar.topAnchor, constant: 8),
            stack.bottomAnchor.constraint(equalTo: bar.bottomAnchor, constant: -8),
            stack.leadingAnchor.constraint(equalTo: bar.leadingAnchor, constant: 16),
            stack.trailingAnchor.constraint(equalTo: bar.trailingAnchor, constant: -16),
            button.heightAnchor.constraint(greaterThanOrEqualToConstant: 44),
        ])
        return bar
    }

    private func toonBalk(_ info: Terugval.Info?) {
        if let info {
            balkLabel.text = "Vorige versie (\(info.versie)) · zonder sync naar GitHub"
            balk.isHidden = false
            webTopZonderBalk.isActive = false
            webTopMetBalk.isActive = true
        } else {
            balk.isHidden = true
            webTopMetBalk.isActive = false
            webTopZonderBalk.isActive = true
        }
    }
}
