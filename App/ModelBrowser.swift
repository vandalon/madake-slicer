import Combine
import SwiftUI
import WebKit

struct ModelSite: Codable, Hashable, Identifiable {
    var id = UUID()
    let name: String
    let url: URL

    static let builtIn: [Self] = [
        ("MakerWorld", "https://makerworld.com/"),
        ("Printables", "https://www.printables.com/model"),
        ("Thingiverse", "https://www.thingiverse.com/search"),
        ("Thangs", "https://thangs.com/explore"),
        ("Cults3D", "https://cults3d.com/en/creations/trending?only_free=true")
    ].compactMap { name, address in
        webURL(address).map { Self(name: name, url: $0) }
    }

    static func webURL(_ address: String) -> URL? {
        let address = address.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !address.isEmpty, address.rangeOfCharacter(from: .whitespacesAndNewlines) == nil else { return nil }
        let completed = address.contains("://") ? address : "https://" + address
        guard let components = URLComponents(string: completed), let scheme = components.scheme?.lowercased(),
              ["https", "http"].contains(scheme), let host = components.host, !host.isEmpty,
              components.user == nil, components.password == nil else { return nil }
        return components.url
    }
}

struct ModelSiteEditor: View {
    let site: ModelSite?
    let save: (ModelSite) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var name: String
    @State private var address: String

    init(site: ModelSite?, save: @escaping (ModelSite) -> Void) {
        self.site = site
        self.save = save
        _name = State(initialValue: site?.name ?? "")
        _address = State(initialValue: site?.url.absoluteString ?? "")
    }

    var body: some View {
        NavigationStack {
            Form {
                TextField(L("Naam van website"), text: $name)
                TextField(L("Websiteadres"), text: $address, prompt: Text("https://example.com"))
                    .keyboardType(.URL)
                    .textContentType(.URL)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                if !address.isEmpty, ModelSite.webURL(address) == nil {
                    Text(L("Voer een geldig HTTP- of HTTPS-adres in.")).foregroundStyle(.secondary)
                }
            }
            .navigationTitle(L(site == nil ? "Website toevoegen" : "Website bewerken"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button(L("Annuleer")) { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button(L("Website opslaan")) {
                        guard let url = ModelSite.webURL(address), let host = url.host else { return }
                        let title = name.trimmingCharacters(in: .whitespacesAndNewlines)
                        save(.init(id: site?.id ?? UUID(), name: title.isEmpty ? host : title, url: url))
                        dismiss()
                    }
                    .disabled(ModelSite.webURL(address) == nil)
                }
            }
        }
    }
}

struct ModelBrowser: View {
    let site: ModelSite
    let importFile: (ModelFile) -> Void
    @Environment(\.openURL) private var openURL
    @State private var webView = ModelWebView.makeBrowser()
    @State private var message: String?
    @State private var downloading = false
    @State private var canGoBack = false
    @State private var canGoForward = false
    @State private var showPasskeyHelp = false
    @State private var archive: DownloadedModelArchive?
    @State private var archiveTask: Task<Void, Never>?
    @State private var archivedFileToImport: URL?
    @State private var archiveToRemove: URL?

    var body: some View {
        ModelWebView(webView: webView, url: site.url,
                     downloadState: { downloading = $0 }, failed: { message = $0 }, finished: handleDownload)
        .navigationTitle(site.name)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar(.hidden, for: .tabBar)
        .onReceive(webView.publisher(for: \.canGoBack)) { canGoBack = $0 }
        .onReceive(webView.publisher(for: \.canGoForward)) { canGoForward = $0 }
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button(L("Inloggen met passkey"), systemImage: "key") { showPasskeyHelp = true }
            }
            ToolbarItem(placement: .primaryAction) {
                Menu(L("Browseropties"), systemImage: "safari") {
                    Button(L("Open in externe browser"), systemImage: "arrow.up.right.square") {
                        let page = webView.url.flatMap { url in
                            ["http", "https"].contains(url.scheme ?? "") ? url : nil
                        }
                        openURL(page ?? site.url)
                    }
                }
            }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            HStack(spacing: 8) {
                Button {
                    if webView.canGoBack { webView.goBack() }
                } label: {
                    Label(L("Vorige pagina"), systemImage: "chevron.backward")
                        .labelStyle(.iconOnly)
                        .frame(width: 44, height: 44)
                }
                .disabled(!canGoBack)
                Button {
                    if webView.canGoForward { webView.goForward() }
                } label: {
                    Label(L("Volgende pagina"), systemImage: "chevron.forward")
                        .labelStyle(.iconOnly)
                        .frame(width: 44, height: 44)
                }
                .disabled(!canGoForward)
                Spacer()
                if downloading || archiveTask != nil {
                    ProgressView(L(downloading ? "Model downloaden…" : "ZIP-bestand openen…"))
                        .font(.footnote)
                }
            }
            .padding(.horizontal, 12)
            .background(.regularMaterial)
        }
        .sheet(item: $archive, onDismiss: finishArchiveSelection) { contents in
            NavigationStack {
                List(contents.models) { model in
                    Button {
                        extract(model, from: contents, waitForPickerDismissal: true)
                    } label: {
                        VStack(alignment: .leading) {
                            Text(model.name)
                            if model.path != model.name {
                                Text(model.path).font(.caption).foregroundStyle(.secondary)
                            }
                        }
                    }
                    .disabled(archiveTask != nil)
                }
                .navigationTitle(L("Kies een model uit het ZIP-bestand"))
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button(L("Annuleer")) { archive = nil }
                            .disabled(archiveTask != nil)
                    }
                }
                .overlay {
                    if archiveTask != nil { ProgressView() }
                }
            }
            .interactiveDismissDisabled(archiveTask != nil)
        }
        .onDisappear {
            archiveTask?.cancel()
            if let archiveToRemove { try? FileManager.default.removeItem(at: archiveToRemove.deletingLastPathComponent()) }
        }
        .alert(L("Inloggen met passkey"), isPresented: $showPasskeyHelp) {
            Button(L("Open in externe browser"), action: openPasskeyBrowser)
            Button(L("Annuleer"), role: .cancel) {}
        } message: {
            Text(L("Log in en download het model in je browser. Pak een ZIP-bestand uit in Bestanden en deel het model met Madake."))
        }
        .alert(L("Download"), isPresented: Binding(
            get: { message != nil },
            set: { if !$0 { message = nil } }
        )) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(message ?? "")
        }
    }

    private func importDownloadedModel(_ file: URL) {
        importFile(ModelFile(file, cleanup: file.deletingLastPathComponent()))
    }

    private func handleDownload(_ file: URL) {
        guard archiveTask == nil, archive == nil else {
            try? FileManager.default.removeItem(at: file.deletingLastPathComponent())
            return
        }
        guard file.pathExtension.lowercased() == "zip" else {
            importDownloadedModel(file)
            return
        }
        archiveToRemove = file
        archiveTask = Task {
            let result = await Task.detached { Result { try DownloadedModelArchive(url: file) } }.value
            guard !Task.isCancelled else { return }
            archiveTask = nil
            switch result {
            case .success(let contents):
                if contents.models.count == 1, let model = contents.models.first {
                    extract(model, from: contents, waitForPickerDismissal: false)
                } else {
                    archive = contents
                }
            case .failure(let error):
                finishArchiveSelection()
                message = error.localizedDescription
            }
        }
    }

    private func extract(_ model: DownloadedModelArchive.Model, from contents: DownloadedModelArchive,
                         waitForPickerDismissal: Bool) {
        archiveTask = Task {
            let worker = Task.detached { Result { try contents.extract(model) } }
            let result = await withTaskCancellationHandler {
                await worker.value
            } onCancel: {
                worker.cancel()
            }
            guard !Task.isCancelled else {
                if case .success(let file) = result { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) }
                return
            }
            archiveTask = nil
            switch result {
            case .success(let file):
                archivedFileToImport = file
            case .failure(let error):
                message = error.localizedDescription
            }
            if waitForPickerDismissal { archive = nil }
            else { finishArchiveSelection() }
        }
    }

    private func finishArchiveSelection() {
        if let archiveToRemove { try? FileManager.default.removeItem(at: archiveToRemove.deletingLastPathComponent()) }
        archiveToRemove = nil
        if let archivedFileToImport {
            self.archivedFileToImport = nil
            importDownloadedModel(archivedFileToImport)
        }
    }

    private func openPasskeyBrowser() {
        let currentPage = webView.url.flatMap { url -> URL? in
            // Start a fresh sign-in at the model site if the embedded view is on an identity provider.
            guard url.scheme == "https", url.host() == site.url.host() else { return nil }
            return url
        }
        openURL(currentPage ?? site.url)
    }
}

private struct ModelWebView: UIViewRepresentable {
    let webView: WKWebView
    let url: URL
    let downloadState: (Bool) -> Void
    let failed: (String) -> Void
    let finished: (URL) -> Void

    static func makeBrowser() -> WKWebView {
        let configuration = WKWebViewConfiguration()
        configuration.mediaTypesRequiringUserActionForPlayback = .all
        configuration.allowsInlineMediaPlayback = true
        configuration.userContentController.addUserScript(WKUserScript(
            source: """
            (() => {
                let playUntil = 0;
                const reset = () => { playUntil = 0; };
                const allow = (event) => {
                    if (event.isTrusted) playUntil = performance.now() + 500;
                };
                window.addEventListener("pointerdown", reset, true);
                window.addEventListener("scroll", reset, true);
                window.addEventListener("click", allow, true);
                window.addEventListener("keydown", (event) => {
                    if (event.key === "Enter" || event.key === " ") allow(event);
                }, true);

                // A scrolling touch can also trigger a page's scripted play().
                const play = HTMLMediaElement.prototype.play;
                HTMLMediaElement.prototype.play = function () {
                    if (this.paused && (playUntil === 0 || performance.now() > playUntil)) {
                        return Promise.reject(new DOMException("Tap to play this media.", "NotAllowedError"));
                    }
                    return play.call(this);
                };
            })();
            """,
            injectionTime: .atDocumentStart,
            forMainFrameOnly: false
        ))
        return WKWebView(frame: .zero, configuration: configuration)
    }

    func makeCoordinator() -> Coordinator { Coordinator(browser: self) }

    func makeUIView(context: Context) -> WKWebView {
        webView.navigationDelegate = context.coordinator
        webView.uiDelegate = context.coordinator
        webView.allowsBackForwardNavigationGestures = true
        webView.load(URLRequest(url: url))
        return webView
    }

    func updateUIView(_ webView: WKWebView, context: Context) {}

    static func dismantleUIView(_ webView: WKWebView, coordinator: Coordinator) {
        coordinator.cancel()
        webView.stopLoading()
    }

    final class Coordinator: NSObject, WKNavigationDelegate, WKUIDelegate, WKDownloadDelegate {
        private let browser: ModelWebView
        private var active: WKDownload?
        private var destination: URL?

        init(browser: ModelWebView) { self.browser = browser }

        private func inferredExtension(_ response: URLResponse) -> String? {
            switch response.mimeType?.lowercased() {
            case "application/zip", "application/x-zip-compressed": "zip"
            case "model/stl", "application/sla", "application/x-stl": "stl"
            case "model/3mf", "application/vnd.ms-package.3dmanufacturing-3dmodel+xml": "3mf"
            case "model/obj", "application/x-wavefront-obj": "obj"
            case "model/step", "application/step", "application/x-step": "step"
            case "model/amf", "application/x-amf": "amf"
            case "model/ply", "application/x-ply": "ply"
            default: nil
            }
        }

        private func canImport(_ filename: String) -> Bool {
            let ext = URL(fileURLWithPath: filename).pathExtension.lowercased()
            return ModelFiles.extensions.contains(ext) || ext == "zip"
        }

        func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
                     decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
            let allowed = ["http", "https", "blob", "about"].contains(action.request.url?.scheme ?? "")
            decisionHandler(allowed ? (action.shouldPerformDownload ? .download : .allow) : .cancel)
        }

        func webView(_ webView: WKWebView, decidePolicyFor response: WKNavigationResponse,
                     decisionHandler: @escaping (WKNavigationResponsePolicy) -> Void) {
            let filename = response.response.suggestedFilename ?? ""
            let headers = (response.response as? HTTPURLResponse)?.value(forHTTPHeaderField: "Content-Disposition")
            let isAttachment = headers?.lowercased().hasPrefix("attachment") == true
            let supported = canImport(filename) || canImport(response.response.url?.lastPathComponent ?? "") ||
                inferredExtension(response.response) != nil
            let download = response.isForMainFrame
                ? (supported || isAttachment || !response.canShowMIMEType)
                : (isAttachment && supported)
            decisionHandler(download ? .download : .allow)
        }

        func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
                     for navigationAction: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
            if navigationAction.targetFrame == nil { webView.load(navigationAction.request) }
            return nil
        }

        func webView(_ webView: WKWebView, navigationAction: WKNavigationAction, didBecome download: WKDownload) {
            start(download)
        }

        func webView(_ webView: WKWebView, navigationResponse: WKNavigationResponse, didBecome download: WKDownload) {
            start(download)
        }

        private func start(_ download: WKDownload) {
            guard active == nil else { download.cancel(nil); return }
            active = download
            download.delegate = self
        }

        func download(_ download: WKDownload, decideDestinationUsing response: URLResponse,
                      suggestedFilename: String, completionHandler: @escaping (URL?) -> Void) {
            if let httpResponse = response as? HTTPURLResponse, !(200...299).contains(httpResponse.statusCode) {
                active = nil
                completionHandler(nil)
                browser.failed(String(format: L("De website gaf een downloadfout (HTTP %@)."), String(httpResponse.statusCode)))
                return
            }
            let filename = URL(fileURLWithPath: suggestedFilename).lastPathComponent
            let resourceName = response.url?.lastPathComponent ?? ""
            let name: String
            if canImport(filename) {
                name = filename
            } else if canImport(resourceName) {
                name = resourceName
            } else if let ext = inferredExtension(response) {
                name = "Model." + ext
            } else if [nil, "application/octet-stream"].contains(response.mimeType?.lowercased()) {
                name = "Model.download"
            } else {
                active = nil
                completionHandler(nil)
                browser.failed(L("Dit bestandstype wordt niet ondersteund."))
                return
            }
            do {
                let files = FileManager.default
                let folder = try files.url(for: .cachesDirectory, in: .userDomainMask,
                                           appropriateFor: nil, create: true)
                    .appendingPathComponent("ModelDownloads", isDirectory: true)
                    .appendingPathComponent(UUID().uuidString, isDirectory: true)
                try files.createDirectory(at: folder, withIntermediateDirectories: true)
                let file = folder.appendingPathComponent(name, isDirectory: false)
                destination = file
                browser.downloadState(true)
                completionHandler(file)
            } catch {
                active = nil
                completionHandler(nil)
                browser.failed(error.localizedDescription)
            }
        }

        func downloadDidFinish(_ download: WKDownload) {
            guard download === active, let file = destination else { return }
            active = nil
            destination = nil
            browser.downloadState(false)
            if file.pathExtension == "download" {
                do {
                    guard let ext = try ModelFiles.inferredDownloadExtension(file) else {
                        try? FileManager.default.removeItem(at: file.deletingLastPathComponent())
                        browser.failed(L("Dit bestandstype wordt niet ondersteund."))
                        return
                    }
                    let model = file.deletingPathExtension().appendingPathExtension(ext)
                    try FileManager.default.moveItem(at: file, to: model)
                    browser.finished(model)
                } catch {
                    try? FileManager.default.removeItem(at: file.deletingLastPathComponent())
                    browser.failed(error.localizedDescription)
                }
            } else {
                browser.finished(file)
            }
        }

        func download(_ download: WKDownload, didFailWithError error: any Error, resumeData: Data?) {
            guard download === active else { return }
            active = nil
            removePartialDownload()
            browser.downloadState(false)
            browser.failed(error.localizedDescription)
        }

        func cancel() {
            if let download = active, let partial = destination {
                download.cancel { _ in try? FileManager.default.removeItem(at: partial.deletingLastPathComponent()) }
            } else {
                active?.cancel(nil)
            }
            active = nil
            destination = nil
        }

        private func removePartialDownload() {
            if let destination { try? FileManager.default.removeItem(at: destination.deletingLastPathComponent()) }
            destination = nil
        }
    }
}
