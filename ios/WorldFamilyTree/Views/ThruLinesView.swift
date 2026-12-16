import SwiftUI
import WebKit
import UniformTypeIdentifiers

/// World Tree ThruLines, fully on the iPhone: no headquarters PC needed.
/// The page (web/thrulines, bundled as the "thrulines" folder) is the same one published in Claude.
/// It imports a GEDCOM, keeps it in this app's web storage, and computes every line, cousin and
/// removal on the device. JARVIS research reaches Wikidata through the native bridge below.
struct ThruLinesView: View {
    @StateObject private var model = ThruLinesModel()
    @State private var importing = false

    var body: some View {
        NavigationStack {
            ThruLinesWebView(model: model)
                .ignoresSafeArea(edges: .bottom)
                .navigationTitle("ThruLines")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button { importing = true } label: { Label("Import GEDCOM", systemImage: "square.and.arrow.down") }
                    }
                }
                .fileImporter(isPresented: $importing, allowedContentTypes: [.data, .text, .plainText], allowsMultipleSelection: false) { result in
                    if case .success(let urls) = result, let url = urls.first { model.importFile(url) }
                }
                .sheet(item: $model.shareItem) { item in ShareSheet(items: [item.url]) }
                .alert("ThruLines", isPresented: Binding(get: { model.message != nil }, set: { if !$0 { model.message = nil } })) {
                    Button("OK", role: .cancel) {}
                } message: { Text(model.message ?? "") }
        }
    }
}

struct ShareItem: Identifiable { let id = UUID(); let url: URL }

@MainActor
final class ThruLinesModel: ObservableObject {
    @Published var shareItem: ShareItem?
    @Published var message: String?
    private var webView: WKWebView?
    private var bridge: ThruLinesBridge?

    func makeWebView() -> WKWebView {
        if let w = webView { return w }
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .default()   // the imported tree persists between launches
        let bridge = ThruLinesBridge(model: self)
        config.userContentController.add(bridge, name: "wt")
        config.userContentController.addScriptMessageHandler(bridge, contentWorld: .page, name: "wtFetch")
        self.bridge = bridge
        let w = WKWebView(frame: .zero, configuration: config)
        w.isOpaque = false
        w.backgroundColor = UIColor(red: 0.04, green: 0.11, blue: 0.08, alpha: 1)
        if #available(iOS 16.4, *) { w.isInspectable = true }
        if let url = Bundle.main.url(forResource: "index", withExtension: "html", subdirectory: "thrulines") {
            w.loadFileURL(url, allowingReadAccessTo: url.deletingLastPathComponent())
        } else {
            w.loadHTMLString("<p style='font:17px -apple-system;padding:20px'>The ThruLines files are missing from this build.</p>", baseURL: nil)
        }
        webView = w
        return w
    }

    /// Reads a GEDCOM picked in Files and hands it to the page.
    func importFile(_ url: URL) {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        guard let data = try? Data(contentsOf: url) else { message = "Could not read \(url.lastPathComponent)."; return }
        let text = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .isoLatin1) ?? ""
        guard text.contains("INDI") else { message = "\(url.lastPathComponent) does not look like a GEDCOM file."; return }
        guard let textJSON = try? String(data: JSONEncoder().encode(text), encoding: .utf8),
              let nameJSON = try? String(data: JSONEncoder().encode(url.lastPathComponent), encoding: .utf8) else { return }
        webView?.evaluateJavaScript("window.wtImport(\(textJSON), \(nameJSON)); true") { [weak self] _, error in
            if let error { Task { @MainActor in self?.message = "Import failed: \(error.localizedDescription)" } }
        }
    }

    func export(filename: String, text: String) {
        let safe = filename.replacingOccurrences(of: "/", with: "-")
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(safe.isEmpty ? "worldtree.ged" : safe)
        do {
            try text.write(to: url, atomically: true, encoding: .utf8)
            shareItem = ShareItem(url: url)
        } catch { message = "Could not prepare the file: \(error.localizedDescription)" }
    }
}

/// JavaScript → Swift. "wt" carries exports; "wtFetch" fetches Wikidata for JARVIS (and nothing else).
final class ThruLinesBridge: NSObject, WKScriptMessageHandler, WKScriptMessageHandlerWithReply {
    weak var model: ThruLinesModel?
    init(model: ThruLinesModel) { self.model = model }

    func userContentController(_ c: WKUserContentController, didReceive message: WKScriptMessage) {
        guard let body = message.body as? [String: Any], (body["type"] as? String) == "export",
              let text = body["text"] as? String else { return }
        let filename = body["filename"] as? String ?? "worldtree.ged"
        Task { @MainActor [weak self] in self?.model?.export(filename: filename, text: text) }
    }

    func userContentController(_ c: WKUserContentController, didReceive message: WKScriptMessage, replyHandler: @escaping (Any?, String?) -> Void) {
        guard let s = message.body as? String, let url = URL(string: s), url.scheme == "https", url.host == "www.wikidata.org" else {
            replyHandler(nil, "Only Wikidata requests are allowed."); return
        }
        var req = URLRequest(url: url, timeoutInterval: 30)
        req.setValue("WorldFamilyTree/0.2 (iOS app; genealogy research)", forHTTPHeaderField: "User-Agent")
        URLSession.shared.dataTask(with: req) { data, resp, err in
            let status = (resp as? HTTPURLResponse)?.statusCode ?? 0
            let text = data.flatMap { String(data: $0, encoding: .utf8) }
            DispatchQueue.main.async {
                if let err { replyHandler(nil, err.localizedDescription) }
                else if status == 200, let text { replyHandler(text, nil) }
                else { replyHandler(nil, "Wikidata answered \(status)") }
            }
        }.resume()
    }
}

struct ThruLinesWebView: UIViewRepresentable {
    let model: ThruLinesModel
    func makeUIView(context: Context) -> WKWebView { model.makeWebView() }
    func updateUIView(_ view: WKWebView, context: Context) {}
}

struct ShareSheet: UIViewControllerRepresentable {
    let items: [Any]
    func makeUIViewController(context: Context) -> UIActivityViewController { UIActivityViewController(activityItems: items, applicationActivities: nil) }
    func updateUIViewController(_ vc: UIActivityViewController, context: Context) {}
}
