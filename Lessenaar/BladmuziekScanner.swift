import AVFoundation
import UIKit
import VisionKit

/// Bladmuziek scannen (#8): de documentscanner van iOS (meerdere pagina's) → één PDF → de bestandskiezer, zodat Ricardo
/// hem in de NAS-map `bladmuziek` bewaart en daarna in Lessenaar kiest. De scan gaat niet naar de pagina en niet over het
/// netwerk; de tijdelijke kopie in de app wordt na het bewaren (of stoppen) weggegooid.
/// Bereikbaar via `window.lessenaarSchil.scan()` (Resources/schil.js) en via het meetscherm (drie vingers).
@MainActor
final class BladmuziekScanner: NSObject, VNDocumentCameraViewControllerDelegate, UIDocumentPickerDelegate,
    UIAdaptivePresentationControllerDelegate {
    enum Uitkomst {
        case bewaard(naam: String, paginas: Int)
        case gestopt(paginas: Int)
        case fout(String)
    }

    private weak var host: UIViewController?
    private var finish: ((Uitkomst) -> Void)?
    private var voorstel = ""
    private var paginas = 0
    private var tempDir: URL?

    var bezig: Bool { finish != nil }

    func start(from host: UIViewController, naam: String, finish: @escaping (Uitkomst) -> Void) {
        guard self.finish == nil else { finish(.fout("bezig")); return }
        guard VNDocumentCameraViewController.isSupported else { finish(.fout("Scannen kan niet op dit toestel.")); return }
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .denied, .restricted:
            finish(.fout("Lessenaar mag de camera niet gebruiken. Zet het aan in Instellingen → Lessenaar → Camera."))
            return
        default:
            break   // nog niet gevraagd: de scanner vraagt het zelf, met de tekst uit NSCameraUsageDescription
        }
        self.host = host
        self.finish = finish
        voorstel = naam
        paginas = 0
        let camera = VNDocumentCameraViewController()
        camera.delegate = self
        camera.modalPresentationStyle = .fullScreen
        host.present(camera, animated: true)
    }

    private func end(_ uitkomst: Uitkomst) {
        if let dir = tempDir { try? FileManager.default.removeItem(at: dir) }
        tempDir = nil
        let done = finish
        finish = nil
        done?(uitkomst)
    }

    // MARK: scanner

    func documentCameraViewControllerDidCancel(_ controller: VNDocumentCameraViewController) {
        controller.dismiss(animated: true) { [weak self] in self?.end(.gestopt(paginas: 0)) }
    }

    func documentCameraViewController(_ controller: VNDocumentCameraViewController, didFailWithError error: Error) {
        controller.dismiss(animated: true) { [weak self] in self?.end(.fout("De scanner stopte: " + error.localizedDescription)) }
    }

    func documentCameraViewController(_ controller: VNDocumentCameraViewController, didFinishWith scan: VNDocumentCameraScan) {
        let images = (0..<scan.pageCount).map { scan.imageOfPage(at: $0) }
        paginas = images.count
        controller.dismiss(animated: true) { [weak self] in
            guard let self else { return }
            guard !images.isEmpty else { self.end(.gestopt(paginas: 0)); return }
            self.askName(images)
        }
    }

    // MARK: naam en bewaren

    private func askName(_ images: [UIImage]) {
        let stamp = DateFormatter()
        stamp.locale = Locale(identifier: "nl_NL")
        stamp.dateFormat = "yyyy-MM-dd HH.mm"
        let standaard = "Scan " + stamp.string(from: Date())
        let alert = UIAlertController(title: "Scan bewaren",
                                      message: "\(images.count) \(images.count == 1 ? "pagina" : "pagina's") als één PDF. Kies hierna de map, bijvoorbeeld bladmuziek op de NAS.",
                                      preferredStyle: .alert)
        alert.addTextField { field in
            field.text = self.voorstel.isEmpty ? standaard : self.voorstel
            field.placeholder = standaard
            field.clearButtonMode = .whileEditing
            field.autocapitalizationType = .sentences
        }
        alert.addAction(UIAlertAction(title: "Weggooien", style: .destructive) { [weak self] _ in
            self?.end(.gestopt(paginas: images.count))
        })
        alert.addAction(UIAlertAction(title: "Bewaren…", style: .default) { [weak self, weak alert] _ in
            let typed = alert?.textFields?.first?.text ?? ""
            self?.save(images, name: Self.fileName(typed, fallback: standaard))
        })
        guard let host else { end(.fout("Lessenaar is niet zichtbaar")); return }
        host.present(alert, animated: true)
    }

    /// Veilige bestandsnaam: geen / \ : of stuurtekens, hooguit 80 tekens, altijd eindigend op .pdf.
    nonisolated static func fileName(_ typed: String, fallback: String) -> String {
        var name = typed.unicodeScalars.map { scalar -> String in
            CharacterSet.controlCharacters.contains(scalar) || "/\\:".unicodeScalars.contains(scalar) ? " " : String(scalar)
        }.joined()
        name = name.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        if name.lowercased().hasSuffix(".pdf") { name = String(name.dropLast(4)).trimmingCharacters(in: .whitespaces) }
        name = String(name.prefix(80))
        while name.hasPrefix(".") { name.removeFirst() }
        if name.isEmpty { name = fallback }
        return name + ".pdf"
    }

    private func save(_ images: [UIImage], name: String) {
        Task.detached(priority: .userInitiated) { [weak self] in
            let data = BladmuziekScanner.pdf(from: images)
            await MainActor.run { self?.pick(data, name: name, pages: images.count) }
        }
    }

    private func pick(_ data: Data, name: String, pages: Int) {
        guard !data.isEmpty, let host else { end(.fout("De PDF kon niet gemaakt worden")); return }
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("scan-" + UUID().uuidString, isDirectory: true)
        let url = dir.appendingPathComponent(name)
        do {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            try data.write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        } catch {
            try? FileManager.default.removeItem(at: dir)
            end(.fout("De PDF kon niet tijdelijk bewaard worden: " + error.localizedDescription))
            return
        }
        tempDir = dir
        let picker = UIDocumentPickerViewController(forExporting: [url], asCopy: true)
        picker.delegate = self
        picker.shouldShowFileExtensions = true
        host.present(picker, animated: true)
        picker.presentationController?.delegate = self   // weggeveegd zonder "Annuleer": toch afronden
    }

    func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
        let saved = urls.first?.lastPathComponent ?? ""
        let pages = paginas
        // Eerst de kiezer weg, dan pas afronden: zo kan het meetscherm zijn melding tonen.
        dismissThenEnd(controller, .bewaard(naam: saved, paginas: pages))
    }

    func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) {
        dismissThenEnd(controller, .gestopt(paginas: paginas))
    }

    func presentationControllerDidDismiss(_ presentationController: UIPresentationController) {
        if finish != nil, tempDir != nil { end(.gestopt(paginas: paginas)) }
    }

    private func dismissThenEnd(_ controller: UIViewController, _ uitkomst: Uitkomst) {
        if controller.presentingViewController != nil {
            controller.dismiss(animated: true) { [weak self] in self?.end(uitkomst) }
        } else {
            end(uitkomst)
        }
    }

    /// Restjes van een scan die midden in het bewaren werd afgebroken (app gestopt): bij het opstarten weg.
    nonisolated static func cleanTemp() {
        let tmp = FileManager.default.temporaryDirectory
        let items = (try? FileManager.default.contentsOfDirectory(at: tmp, includingPropertiesForKeys: nil)) ?? []
        for url in items where url.lastPathComponent.hasPrefix("scan-") { try? FileManager.default.removeItem(at: url) }
    }

    // MARK: PDF

    /// Eén pagina per scan, 595 pt breed (A4), hoogte naar verhouding. Beelden als JPEG (lange zijde hooguit 2400 px),
    /// zodat een blad van een paar pagina's een paar MB blijft en pdf.js hem vlot toont.
    nonisolated static func pdf(from images: [UIImage]) -> Data {
        let data = NSMutableData()
        guard let consumer = CGDataConsumer(data: data as CFMutableData) else { return Data() }
        var a4 = CGRect(x: 0, y: 0, width: 595, height: 842)
        guard let context = CGContext(consumer: consumer, mediaBox: &a4, nil) else { return Data() }
        var count = 0
        for image in images {
            guard let cg = jpeg(image), cg.width > 0, cg.height > 0 else { continue }
            var page = CGRect(x: 0, y: 0, width: 595, height: (595 * CGFloat(cg.height) / CGFloat(cg.width)).rounded())
            context.beginPage(mediaBox: &page)
            context.draw(cg, in: page)
            context.endPage()
            count += 1
        }
        context.closePDF()
        return count == images.count ? data as Data : Data()
    }

    nonisolated private static func jpeg(_ image: UIImage) -> CGImage? {
        let longest = max(image.size.width * image.scale, image.size.height * image.scale)
        guard longest > 0 else { return nil }
        let factor = min(1, 2400 / longest)
        let size = CGSize(width: (image.size.width * image.scale * factor).rounded(),
                          height: (image.size.height * image.scale * factor).rounded())
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        // Tekenen zet ook de oriëntatie van de foto recht.
        let flat = UIGraphicsImageRenderer(size: size, format: format).image { _ in image.draw(in: CGRect(origin: .zero, size: size)) }
        guard let bytes = flat.jpegData(compressionQuality: 0.75), let provider = CGDataProvider(data: bytes as CFData) else { return nil }
        return CGImage(jpegDataProviderSource: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
    }
}
