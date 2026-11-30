import CryptoKit
import Foundation
import JavaScriptCore

/// Terugval op de laatste goede versie (#8). De schil bewaart de HTML van de site en pdf.js van de laatste versie die
/// goed startte (zelftest van die versie zonder rood, zie Resources/terugval.js) in Application Support/Terugval.
/// Laadt een nieuwe versie niet, dan kan Ricardo die kopie kiezen. Ze wordt geladen met `loadSimulatedRequest` op
/// precies de URL van de site, dus met dezelfde origin en dezelfde opslag (IndexedDB, localStorage); nooit via
/// file:// of een eigen schema. In terugvalmodus staat GitHub dicht (`regels`), zodat een oude versie niets naar de
/// data-repo kan schrijven.
enum Terugval {
    struct Info: Codable {
        var versie: String
        var pdfjs: String
        var sha256: String
        var bewaardOp: Date
    }

    struct Kopie {
        var info: Info
        var html: Data
        var scripts: [String]   // pdf.min.js en pdf.worker.min.js, in die volgorde
    }

    static let scriptNames = ["pdf.min.js", "pdf.worker.min.js"]

    /// Content rule list voor terugvalmodus: niets naar de API van GitHub (sync, back-up, meldingen). Google Fonts ook
    /// dicht: die stylesheet houdt op een traag netwerk het opstarten op; het systeemlettertype is goed genoeg.
    static let regels = #"[{"trigger":{"url-filter":"^https?://api\\.github\\.com"},"action":{"type":"block"}},"#
        + #"{"trigger":{"url-filter":"^https?://fonts\\.googleapis\\.com"},"action":{"type":"block"}},"#
        + #"{"trigger":{"url-filter":"^https?://fonts\\.gstatic\\.com"},"action":{"type":"block"}}]"#

    static var dir: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return base.appendingPathComponent("Terugval", isDirectory: true)
    }

    static func info() -> Info? {
        guard let data = try? Data(contentsOf: dir.appendingPathComponent("meta.json")) else { return nil }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try? decoder.decode(Info.self, from: data)
    }

    /// De bewaarde kopie, alleen als alles er is en de HTML nog precies is wat er bewaard werd.
    static func lees() -> Kopie? {
        guard let info = info(), let html = try? Data(contentsOf: dir.appendingPathComponent("index.html")),
              sha256(html) == info.sha256 else { return nil }
        var scripts: [String] = []
        for name in scriptNames {
            guard let data = try? Data(contentsOf: dir.appendingPathComponent(name)),
                  let text = String(data: data, encoding: .utf8) else { return nil }
            scripts.append(text)
        }
        return Kopie(info: info, html: html, scripts: scripts)
    }

    static func sha256(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    // MARK: terugval.js buiten de pagina (JavaScriptCore): één bron voor de regels, getest in tests/terugval.test.mjs

    static func context() -> JSContext? {
        guard let url = Bundle.main.url(forResource: "terugval", withExtension: "js"),
              let source = try? String(contentsOf: url, encoding: .utf8), let context = JSContext() else { return nil }
        context.evaluateScript(source)
        return context
    }

    private static func call(_ context: JSContext?, _ name: String, _ arguments: [Any]) -> JSValue? {
        guard let api = context?.objectForKeyedSubscript("__lessenaarTerugval"), !api.isUndefined,
              let function = api.objectForKeyedSubscript(name), !function.isUndefined else { return nil }
        return function.call(withArguments: arguments)
    }

    /// De expressie die de pagina peilt (zie `vraag` in terugval.js).
    static func vraag(_ context: JSContext?, ms: Int, terugval: Bool) -> String? {
        guard let value = call(context, "vraag", [ms, terugval]), value.isString else { return nil }
        return value.toString()
    }

    static func bron(_ html: String) -> (versie: String?, pdfjs: String?) {
        guard let value = call(context(), "bron", [html]) else { return (nil, nil) }
        let field: (String) -> String? = { key in
            guard let v = value.objectForKeyedSubscript(key), v.isString else { return nil }
            return v.toString()
        }
        return (field("versie"), field("pdfjs"))
    }

    // MARK: bewaren

    /// Haalt de site opnieuw op en bewaart hem alleen als het precies `versie` is (de versie die net goed startte).
    /// Bestaat er al een kopie van die versie, dan gebeurt er niets. Eerst alles in een nieuwe map, dan pas wisselen.
    static func bewaar(versie: String, site: URL) async -> Bool {
        if info()?.versie == versie, lees() != nil { return true }
        guard let html = await get(site), let text = String(data: html, encoding: .utf8) else { return false }
        let gevonden = bron(text)
        guard gevonden.versie == versie, let pad = gevonden.pdfjs else { return false }
        var scripts: [Data] = []
        for name in scriptNames {
            guard let url = URL(string: pad + name, relativeTo: site)?.absoluteURL, url.host == site.host,
                  let data = await get(url) else { return false }
            scripts.append(data)
        }
        let fm = FileManager.default
        let parent = dir.deletingLastPathComponent()
        let nieuw = parent.appendingPathComponent("Terugval-nieuw-" + UUID().uuidString, isDirectory: true)
        do {
            try fm.createDirectory(at: nieuw, withIntermediateDirectories: true)
            try html.write(to: nieuw.appendingPathComponent("index.html"))
            for (name, data) in zip(scriptNames, scripts) { try data.write(to: nieuw.appendingPathComponent(name)) }
            let encoder = JSONEncoder()
            encoder.dateEncodingStrategy = .iso8601
            let info = Info(versie: versie, pdfjs: pad, sha256: sha256(html), bewaardOp: Date())
            try encoder.encode(info).write(to: nieuw.appendingPathComponent("meta.json"))
            if fm.fileExists(atPath: dir.path) {
                _ = try fm.replaceItemAt(dir, withItemAt: nieuw)   // in één stap (APFS); de oude map gaat weg
            } else {
                try fm.moveItem(at: nieuw, to: dir)
            }
            return true
        } catch {
            try? fm.removeItem(at: nieuw)
            return false
        }
    }

    /// Restjes van een afgebroken bewaarbeurt (app gestopt tijdens het schrijven).
    static func opruimen() {
        let fm = FileManager.default
        let parent = dir.deletingLastPathComponent()
        let items = (try? fm.contentsOfDirectory(at: parent, includingPropertiesForKeys: nil)) ?? []
        for url in items where url.lastPathComponent.hasPrefix("Terugval-") { try? fm.removeItem(at: url) }
    }

    private static func get(_ url: URL) async -> Data? {
        let request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 30)
        guard let (data, response) = try? await URLSession.shared.data(for: request),
              (response as? HTTPURLResponse)?.statusCode == 200, !data.isEmpty else { return nil }
        return data
    }
}
