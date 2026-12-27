import AppKit
import Combine
import CryptoKit
import Foundation
import Network
import Security
import SwiftUI
import WebKit

private enum LocalStateCipher {
    private static let header = Data("DELTA-AESGCM-1\n".utf8)
    private static let keyService = "com.delta.browser.local-state"
    private static let keyAccount = "aes-gcm-256"

    static func seal(_ data: Data, purpose: String) throws -> Data {
        let box = try AES.GCM.seal(data, using: key(createIfMissing: true), authenticating: Data(purpose.utf8))
        guard let combined = box.combined else {
            throw CocoaError(.fileWriteUnknown)
        }
        return header + combined
    }

    static func open(_ data: Data, purpose: String) throws -> Data? {
        guard data.starts(with: header) else { return nil }
        let box = try AES.GCM.SealedBox(combined: Data(data.dropFirst(header.count)))
        return try AES.GCM.open(box, using: key(createIfMissing: false), authenticating: Data(purpose.utf8))
    }

    private static func key(createIfMissing: Bool) throws -> SymmetricKey {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: keyService,
            kSecAttrAccount as String: keyAccount,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecSuccess {
            guard let data = result as? Data, data.count == 32 else {
                throw CocoaError(.fileReadCorruptFile)
            }
            return SymmetricKey(data: data)
        }
        guard status == errSecItemNotFound else {
            throw NSError(domain: NSOSStatusErrorDomain, code: Int(status))
        }
        guard createIfMissing else {
            throw NSError(domain: NSOSStatusErrorDomain, code: Int(errSecItemNotFound))
        }

        let generatedKey = SymmetricKey(size: .bits256)
        let keyData = generatedKey.withUnsafeBytes { Data($0) }
        var item = query
        item.removeValue(forKey: kSecReturnData as String)
        item.removeValue(forKey: kSecMatchLimit as String)
        item[kSecValueData as String] = keyData
        let addStatus = SecItemAdd(item as CFDictionary, nil)
        if addStatus == errSecSuccess {
            return generatedKey
        }
        if addStatus == errSecDuplicateItem {
            return try key(createIfMissing: false)
        }
        throw NSError(domain: NSOSStatusErrorDomain, code: Int(addStatus))
    }
}

@MainActor
final class BrowserPreferences: ObservableObject {
    private static let legacyKeys = [
        "delta.homepage", "delta.searchEngine", "delta.newTabMode", "delta.startupMode",
        "delta.theme", "delta.zoom", "delta.downloadFolder", "delta.dinoBest",
        "delta.safeBrowsingEnabled", "delta.safeBrowsingAPIKey", "delta.googleAIMode",
        "delta.automaticUpdates"
    ]

    private struct SavedValues: Codable {
        var homepage: String
        var searchEngine: String
        var newTabMode: String
        var startupMode: String
        var theme: String
        var zoom: Double
        var downloadFolder: String
        var dinoBest: Int
        var safeBrowsingEnabled: Bool
        var safeBrowsingAPIKey: String
        var googleAIMode: Bool
        var automaticUpdates: Bool

        init(homepage: String, searchEngine: String, newTabMode: String, startupMode: String,
             theme: String, zoom: Double, downloadFolder: String, dinoBest: Int,
             safeBrowsingEnabled: Bool, safeBrowsingAPIKey: String, googleAIMode: Bool,
             automaticUpdates: Bool) {
            self.homepage = homepage
            self.searchEngine = searchEngine
            self.newTabMode = newTabMode
            self.startupMode = startupMode
            self.theme = theme
            self.zoom = zoom
            self.downloadFolder = downloadFolder
            self.dinoBest = dinoBest
            self.safeBrowsingEnabled = safeBrowsingEnabled
            self.safeBrowsingAPIKey = safeBrowsingAPIKey
            self.googleAIMode = googleAIMode
            self.automaticUpdates = automaticUpdates
        }

        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            homepage = try container.decode(String.self, forKey: .homepage)
            searchEngine = try container.decode(String.self, forKey: .searchEngine)
            newTabMode = try container.decode(String.self, forKey: .newTabMode)
            startupMode = try container.decode(String.self, forKey: .startupMode)
            theme = try container.decode(String.self, forKey: .theme)
            zoom = try container.decode(Double.self, forKey: .zoom)
            downloadFolder = try container.decode(String.self, forKey: .downloadFolder)
            dinoBest = try container.decode(Int.self, forKey: .dinoBest)
            safeBrowsingEnabled = try container.decodeIfPresent(Bool.self, forKey: .safeBrowsingEnabled) ?? true
            safeBrowsingAPIKey = try container.decodeIfPresent(String.self, forKey: .safeBrowsingAPIKey) ?? ""
            googleAIMode = try container.decodeIfPresent(Bool.self, forKey: .googleAIMode) ?? false
            automaticUpdates = try container.decodeIfPresent(Bool.self, forKey: .automaticUpdates) ?? true
        }
    }

    static let shared = BrowserPreferences()
    private let defaults = UserDefaults.standard
    private let preferencesURL: URL
    private var ready = false
    private var canPersist = true
    private var migrationNeeded = false

    @Published var homepage: String { didSet { persist() } }
    @Published var searchEngine: String { didSet { persist() } }
    @Published var newTabMode: String { didSet { persist() } }
    @Published var startupMode: String { didSet { persist() } }
    @Published var theme: String { didSet { persist() } }
    @Published var zoom: Double { didSet { persist() } }
    @Published var downloadFolder: String { didSet { persist() } }
    @Published var dinoBest: Int { didSet { persist() } }
    @Published var safeBrowsingEnabled: Bool { didSet { persist() } }
    @Published var safeBrowsingAPIKey: String { didSet { persist() } }
    @Published var googleAIMode: Bool { didSet { persist() } }
    @Published var automaticUpdates: Bool { didSet { persist() } }

    private init() {
        let defaults = UserDefaults.standard
        let legacyKeys = Self.legacyKeys
        let directory = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Delta", isDirectory: true)
        preferencesURL = directory.appendingPathComponent("preferences.enc")
        var values = SavedValues(
            homepage: defaults.string(forKey: "delta.homepage") ?? "https://www.google.com",
            searchEngine: defaults.string(forKey: "delta.searchEngine") ?? "Google",
            newTabMode: defaults.string(forKey: "delta.newTabMode") ?? "home",
            startupMode: defaults.string(forKey: "delta.startupMode") ?? "restore",
            theme: defaults.string(forKey: "delta.theme") ?? "Системная",
            zoom: defaults.object(forKey: "delta.zoom") == nil
                ? 1.0 : defaults.double(forKey: "delta.zoom").clamped(to: 0.8...1.2, fallback: 1.0),
            downloadFolder: defaults.string(forKey: "delta.downloadFolder") ?? NSHomeDirectory() + "/Downloads",
            dinoBest: max(0, defaults.integer(forKey: "delta.dinoBest")),
            safeBrowsingEnabled: defaults.object(forKey: "delta.safeBrowsingEnabled") as? Bool ?? true,
            safeBrowsingAPIKey: defaults.string(forKey: "delta.safeBrowsingAPIKey") ?? "",
            googleAIMode: defaults.object(forKey: "delta.googleAIMode") as? Bool ?? false,
            automaticUpdates: defaults.object(forKey: "delta.automaticUpdates") as? Bool ?? true
        )

        if FileManager.default.fileExists(atPath: preferencesURL.path) {
            do {
                let data = try Data(contentsOf: preferencesURL)
                guard let plaintext = try LocalStateCipher.open(data, purpose: "browser-preferences"),
                      let saved = try? JSONDecoder().decode(SavedValues.self, from: plaintext) else {
                    throw CocoaError(.fileReadCorruptFile)
                }
                values = saved
                migrationNeeded = legacyKeys.contains { defaults.object(forKey: $0) != nil }
            } catch {
                canPersist = false
                NSLog("Delta could not decrypt browser preferences; existing data will be preserved: %@",
                      error.localizedDescription)
            }
        } else {
            migrationNeeded = legacyKeys.contains { defaults.object(forKey: $0) != nil }
        }

        homepage = values.homepage
        searchEngine = values.searchEngine
        newTabMode = values.newTabMode
        startupMode = values.startupMode
        theme = values.theme
        zoom = values.zoom
        downloadFolder = values.downloadFolder
        dinoBest = values.dinoBest
        safeBrowsingEnabled = values.safeBrowsingEnabled
        safeBrowsingAPIKey = values.safeBrowsingAPIKey
        googleAIMode = values.googleAIMode
        automaticUpdates = values.automaticUpdates
        ready = true
        if migrationNeeded && canPersist { persist() }
    }

    private func persist() {
        guard ready, canPersist else { return }
        let values = SavedValues(
            homepage: homepage,
            searchEngine: searchEngine,
            newTabMode: newTabMode,
            startupMode: startupMode,
            theme: theme,
            zoom: zoom,
            downloadFolder: downloadFolder,
            dinoBest: dinoBest,
            safeBrowsingEnabled: safeBrowsingEnabled,
            safeBrowsingAPIKey: safeBrowsingAPIKey,
            googleAIMode: googleAIMode,
            automaticUpdates: automaticUpdates
        )
        do {
            let directory = preferencesURL.deletingLastPathComponent()
            try FileManager.default.createDirectory(
                at: directory,
                withIntermediateDirectories: true,
                attributes: [.posixPermissions: 0o700]
            )
            try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: directory.path)
            let plaintext = try JSONEncoder().encode(values)
            try LocalStateCipher.seal(plaintext, purpose: "browser-preferences")
                .write(to: preferencesURL, options: .atomic)
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: preferencesURL.path)
            if migrationNeeded {
                for key in Self.legacyKeys {
                    defaults.removeObject(forKey: key)
                }
                migrationNeeded = false
            }
        } catch {
            canPersist = false
            NSLog("Delta could not save encrypted browser preferences: %@", error.localizedDescription)
        }
    }
}

private extension Double {
    func clamped(to range: ClosedRange<Double>, fallback: Double) -> Double {
        isFinite ? min(max(self, range.lowerBound), range.upperBound) : fallback
    }
}

struct BrowserItem: Identifiable, Codable, Equatable {
    var id = UUID()
    var title: String
    var url: String
    var date = Date()
}

struct DownloadItem: Identifiable, Codable, Equatable {
    var id = UUID()
    var name: String
    var path: String
    var progress: Double
    var isComplete: Bool
    var error: String?
    var bytesWritten: Int64 = 0
    var expectedBytes: Int64 = 0
}

@MainActor
final class BrowserTab: ObservableObject, Identifiable {
    let id = UUID()
    let webView: WKWebView
    private var webViewObservations: [NSKeyValueObservation] = []
    @Published var title = "Новая вкладка"
    @Published var address = ""
    @Published var isLoading = false
    @Published var canGoBack = false
    @Published var canGoForward = false
    @Published var isHome = true
    @Published var isAbout = false
    @Published var isOffline = false
    @Published var favicon: NSImage?
    @Published var loadError: String?
    var allowedLocalFileURL: URL?
    var safeBrowsingOverrideURL: URL?

    init() {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .default()
        configuration.preferences.isElementFullscreenEnabled = true
        webView = WKWebView(frame: .zero, configuration: configuration)
        webView.allowsBackForwardNavigationGestures = true
        webViewObservations = [
            webView.observe(\.title, options: [.new]) { [weak self] view, _ in
                DispatchQueue.main.async {
                    guard let self, let title = view.title, !title.isEmpty else { return }
                    self.title = title
                }
            },
            webView.observe(\.url, options: [.new]) { [weak self] view, _ in
                DispatchQueue.main.async {
                    guard let self, let url = view.url, !self.isHome, !self.isAbout, !self.isOffline else { return }
                    self.address = url.absoluteString
                }
            },
            webView.observe(\.isLoading, options: [.new]) { [weak self] view, _ in
                DispatchQueue.main.async { self?.isLoading = view.isLoading }
            },
            webView.observe(\.canGoBack, options: [.new]) { [weak self] view, _ in
                DispatchQueue.main.async { self?.canGoBack = view.canGoBack }
            },
            webView.observe(\.canGoForward, options: [.new]) { [weak self] view, _ in
                DispatchQueue.main.async { self?.canGoForward = view.canGoForward }
            }
        ]
    }

    func syncNavigationState() {
        canGoBack = webView.canGoBack
        canGoForward = webView.canGoForward
        isLoading = webView.isLoading
        if let pageTitle = webView.title, !pageTitle.isEmpty {
            title = pageTitle
        }
        if let url = webView.url, !isAbout && !isOffline && !isHome {
            address = url.absoluteString
        }
    }
}

@MainActor
final class BrowserStore: ObservableObject {
    static weak var active: BrowserStore?

    @Published var tabs: [BrowserTab] = []
    @Published var selectedTabID: UUID?
    @Published var bookmarks: [BrowserItem] = []
    @Published var history: [BrowserItem] = []
    @Published var downloads: [DownloadItem] = []
    @Published var documentOpenError: String?

    private var tabSubscriptions: [UUID: AnyCancellable] = [:]
    private let defaults = UserDefaults.standard
    private let privateStateURL: URL
    private var privateState: [String: Data] = [:]
    private var privateStateCanPersist = true
    private let preferences = BrowserPreferences.shared
    private let pathMonitor = NWPathMonitor()
    private let monitorQueue = DispatchQueue(label: "com.delta.browser.network")
    private var networkIsAvailable = true
    private var recentlyClosedURLs: [String] = []

    var selectedTab: BrowserTab? {
        tabs.first { $0.id == selectedTabID }
    }

    init() {
        let supportDirectory = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Delta", isDirectory: true)
        privateStateURL = supportDirectory.appendingPathComponent("browser-state.json")
        loadPrivateState()
        bookmarks = (decode([BrowserItem].self, key: "delta.bookmarks") ?? []).filter(Self.isSafeWebItem).prefix(500).map { $0 }
        if bookmarks.isEmpty {
            bookmarks = [
            BrowserItem(title: "Google", url: "https://www.google.com"),
            BrowserItem(title: "YouTube", url: "https://www.youtube.com"),
            BrowserItem(title: "Wikipedia", url: "https://www.wikipedia.org"),
            BrowserItem(title: "GitHub", url: "https://github.com"),
            BrowserItem(title: "Roblox", url: "https://www.roblox.com")
            ]
        }
        history = (decode([BrowserItem].self, key: "delta.history") ?? []).filter(Self.isSafeWebItem).prefix(1000).map { $0 }
        downloads = (decode([DownloadItem].self, key: "delta.downloads") ?? []).filter {
            $0.path.count < 4096 && !$0.path.contains("\0") && $0.name.count < 512
        }.prefix(500).map { $0 }
        pathMonitor.pathUpdateHandler = { [weak self] path in
            Task { @MainActor in self?.networkIsAvailable = path.status == .satisfied }
        }
        pathMonitor.start(queue: monitorQueue)

        let startupMode = preferences.startupMode
        let savedTabs = startupMode == "restore"
            ? (decode([String].self, key: "delta.openTabs") ?? []).filter(Self.isRestorable).prefix(20)
            : []
        if !savedTabs.isEmpty {
            for url in savedTabs.prefix(20) where Self.isRestorable(url) {
                if url == "about" {
                    let tab = BrowserTab()
                    register(tab)
                    showAbout(in: tab)
                } else if url == "delta://home" {
                    let tab = BrowserTab()
                    register(tab)
                } else {
                    newTab(initialAddress: url)
                }
            }
        } else {
            newTab()
            if startupMode == "homepage" {
                navigate(preferences.homepage)
            }
        }
    }

    func newTab(initialAddress: String? = nil) {
        let tab = BrowserTab()
        register(tab)
        if let initialAddress {
            navigate(initialAddress, in: tab)
        } else if preferences.newTabMode == "about" {
            showAbout(in: tab)
        }
        persistOpenTabs()
    }

    func closeTab(_ tab: BrowserTab) {
        if !tab.address.isEmpty && !tab.isHome && !tab.isAbout && !tab.isOffline {
            recentlyClosedURLs.append(tab.address)
            recentlyClosedURLs = Array(recentlyClosedURLs.suffix(10))
        }
        tab.webView.stopLoading()
        tabSubscriptions[tab.id] = nil
        tabs.removeAll { $0.id == tab.id }
        if tabs.isEmpty {
            newTab()
        } else if selectedTabID == tab.id {
            selectedTabID = tabs.last?.id
        }
        persistOpenTabs()
    }

    func reopenClosedTab() {
        guard let url = recentlyClosedURLs.popLast() else { return }
        newTab(initialAddress: url)
    }

    func selectTab(_ tab: BrowserTab) {
        selectedTabID = tab.id
    }

    func navigate(_ input: String, in tab: BrowserTab? = nil) {
        guard let tab = tab ?? selectedTab else { return }
        let text = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        if text.hasPrefix("/") {
            openHTMLFile(URL(fileURLWithPath: text), in: tab)
            return
        }
        if text.caseInsensitiveCompare("about") == .orderedSame ||
            text.caseInsensitiveCompare("about:blank") == .orderedSame {
            showAbout(in: tab)
            return
        }

        let destination: URL?
        if let parsed = URL(string: text), let scheme = parsed.scheme?.lowercased(),
           scheme == "file", parsed.isFileURL {
            openHTMLFile(parsed, in: tab)
            return
        } else if let parsed = URL(string: text), let scheme = parsed.scheme?.lowercased(),
                  ["http", "https"].contains(scheme), parsed.host != nil {
            destination = parsed
        } else if !text.contains(where: \.isWhitespace),
                  text.contains("."),
                  let parsed = URL(string: "https://" + text),
                  parsed.host != nil {
            destination = parsed
        } else {
            let query = text.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? text
            let engine = preferences.searchEngine
            let base: String
            switch engine {
            case "DuckDuckGo": base = "https://duckduckgo.com/?q="
            case "Bing": base = "https://www.bing.com/search?q="
            default: base = preferences.googleAIMode
                ? "https://gemini.google.com/app?q="
                : "https://www.google.com/search?q="
            }
            destination = URL(string: base + query)
        }

        guard let destination else { return }
        tab.isHome = false
        tab.isAbout = false
        tab.isOffline = false
        tab.loadError = nil
        tab.title = "Загрузка…"
        tab.address = destination.absoluteString
        tab.webView.load(URLRequest(url: destination, cachePolicy: .useProtocolCachePolicy, timeoutInterval: 120))
        persistOpenTabs()
    }

    func openHTMLFile(_ url: URL, in existingTab: BrowserTab? = nil) {
        let fileURL = url.standardizedFileURL
        let supportedExtensions = ["html", "htm", "xhtml"]
        guard fileURL.isFileURL, supportedExtensions.contains(fileURL.pathExtension.lowercased()) else {
            documentOpenError = "Delta может открыть HTML-файлы с расширением .html, .htm или .xhtml."
            return
        }
        guard FileManager.default.isReadableFile(atPath: fileURL.path) else {
            documentOpenError = "Файл не найден или у Delta нет прав на его чтение."
            return
        }
        guard let fileSize = try? fileURL.resourceValues(forKeys: [.fileSizeKey]).fileSize,
              fileSize <= 10 * 1024 * 1024 else {
            documentOpenError = "HTML-файл должен быть не больше 10 МиБ."
            return
        }

        let tab = existingTab ?? BrowserTab()
        if existingTab == nil { register(tab) }
        tab.isHome = false
        tab.isAbout = false
        tab.isOffline = false
        tab.loadError = nil
        tab.title = "Загрузка…"
        tab.address = fileURL.absoluteString
        tab.allowedLocalFileURL = fileURL
        tab.webView.loadFileURL(fileURL, allowingReadAccessTo: fileURL)
        persistOpenTabs()
    }

    func showHome(in tab: BrowserTab? = nil) {
        navigate(preferences.homepage, in: tab)
    }

    func showAbout(in tab: BrowserTab) {
        tab.webView.stopLoading()
        tab.title = "about"
        tab.address = "about"
        tab.isHome = false
        tab.isAbout = true
        tab.isOffline = false
        tab.loadError = nil
        persistOpenTabs()
    }

    func showOffline(in tab: BrowserTab) {
        tab.title = "Нет подключения к интернету"
        tab.address = ""
        tab.isHome = false
        tab.isAbout = false
        tab.isOffline = true
        tab.loadError = nil
    }

    func handleNavigationFailure(_ error: Error, in tab: BrowserTab) {
        let nsError = error as NSError
        guard nsError.code != NSURLErrorCancelled else { return }
        tab.loadError = error.localizedDescription
        let networkErrors = [
            NSURLErrorNotConnectedToInternet,
            NSURLErrorNetworkConnectionLost,
            NSURLErrorCannotFindHost,
            NSURLErrorCannotConnectToHost,
            NSURLErrorDNSLookupFailed,
            NSURLErrorTimedOut
        ]
        guard nsError.domain == NSURLErrorDomain, networkErrors.contains(nsError.code) else { return }
        guard networkIsAvailable else {
            showOffline(in: tab)
            return
        }

        let failedAddress = tab.address
        let probes = [
            URL(string: "https://www.apple.com/library/test/success.html")!,
            URL(string: "https://www.cloudflare.com/cdn-cgi/trace")!
        ]
        Task { @MainActor in
            let results = await withTaskGroup(of: Bool.self, returning: [Bool].self) { group in
                for url in probes {
                    group.addTask {
                        do {
                            let request = URLRequest(url: url, timeoutInterval: 4)
                            let (_, response) = try await URLSession.shared.data(for: request)
                            return (response as? HTTPURLResponse) != nil
                        } catch let error as URLError {
                            NSLog("Delta connectivity probe failed: %@", error.localizedDescription)
                            return false
                        } catch {
                            NSLog("Delta connectivity probe encountered an unexpected error: %@", error.localizedDescription)
                            return true
                        }
                    }
                }
                var results: [Bool] = []
                for await result in group { results.append(result) }
                return results
            }
            if results.allSatisfy({ !$0 }), tab.address == failedAddress {
                showOffline(in: tab)
            }
        }
    }

    func recordVisit(_ tab: BrowserTab) {
        guard !tab.address.isEmpty, !tab.isHome, !tab.isAbout, !tab.isOffline,
              Self.isSafeWebURL(tab.address) else { return }
        let item = BrowserItem(title: tab.title, url: tab.address)
        history.insert(BrowserItem(title: String(item.title.prefix(512)), url: item.url, date: item.date), at: 0)
        history = Array(history.prefix(1000))
        persist(history, key: "delta.history")
    }

    func addBookmark(url: String, title: String) {
        guard Self.isSafeWebURL(url), !bookmarks.contains(where: { $0.url == url }) else { return }
        bookmarks.insert(BrowserItem(title: String(title.prefix(512)), url: url), at: 0)
        persist(bookmarks, key: "delta.bookmarks")
    }

    func removeBookmark(_ item: BrowserItem) {
        bookmarks.removeAll { $0.id == item.id }
        persist(bookmarks, key: "delta.bookmarks")
    }

    func clearHistory() {
        history.removeAll()
        persist(history, key: "delta.history")
    }

    func clearWebsiteData() {
        let types = WKWebsiteDataStore.allWebsiteDataTypes()
        WKWebsiteDataStore.default().removeData(ofTypes: types, modifiedSince: .distantPast) {}
    }

    func persistOpenTabs() {
        let urls = tabs.compactMap { tab -> String? in
            guard !tab.isOffline else { return nil }
            if tab.isAbout { return "about" }
            if tab.isHome { return "delta://home" }
            guard Self.isRestorable(tab.address) else { return nil }
            return tab.address
        }
        persist(urls, key: "delta.openTabs")
    }

    func updateDownload(_ item: DownloadItem) {
        if let index = downloads.firstIndex(where: { $0.id == item.id }) {
            downloads[index] = item
        } else {
            downloads.insert(item, at: 0)
        }
        persist(downloads, key: "delta.downloads")
    }

    func openDownloadsFolder() {
        let path = preferences.downloadFolder
        NSWorkspace.shared.open(URL(fileURLWithPath: path, isDirectory: true))
    }

    func openDownload(_ item: DownloadItem) {
        let folder = URL(fileURLWithPath: preferences.downloadFolder)
            .standardizedFileURL.resolvingSymlinksInPath()
        let file = URL(fileURLWithPath: item.path).standardizedFileURL.resolvingSymlinksInPath()
        guard item.isComplete, file.path.hasPrefix(folder.path + "/"),
              FileManager.default.fileExists(atPath: file.path) else {
            NSLog("Delta refused to open an invalid saved download path: %@", item.path)
            return
        }
        NSWorkspace.shared.open(file)
    }

    private func persist<T: Encodable>(_ value: T, key: String) {
        guard privateStateCanPersist else {
            NSLog("Delta skipped saving %@ because encrypted browser state is unavailable", key)
            return
        }
        do {
            privateState[key] = try JSONEncoder().encode(value)
            try savePrivateState()
        } catch {
            privateStateCanPersist = false
            NSLog("Delta could not save private browser data %@: %@", key, error.localizedDescription)
        }
    }

    private func register(_ tab: BrowserTab) {
        tabs.append(tab)
        selectedTabID = tab.id
        tabSubscriptions[tab.id] = tab.objectWillChange.sink { [weak self] _ in
            Task { @MainActor in self?.objectWillChange.send() }
        }
    }

    private func decode<T: Decodable>(_ type: T.Type, key: String) -> T? {
        guard let data = privateState[key] else { return nil }
        do {
            return try JSONDecoder().decode(type, from: data)
        } catch {
            NSLog("Delta could not load %@: %@", key, error.localizedDescription)
            return nil
        }
    }

    private static func isSafeWebItem(_ item: BrowserItem) -> Bool {
        item.title.count <= 512 && item.url.count <= 4096 && isSafeWebURL(item.url)
    }

    private static func isSafeWebURL(_ value: String) -> Bool {
        guard let url = URL(string: value), let scheme = url.scheme?.lowercased(),
              ["http", "https"].contains(scheme), url.host != nil,
              url.user == nil, url.password == nil, value.count <= 4096 else {
            return false
        }
        return true
    }

    private static func isRestorable(_ value: String) -> Bool {
        isSafeWebURL(value) || value == "about" || value == "about:blank" || value == "delta://home"
    }

    private func loadPrivateState() {
        let directory = privateStateURL.deletingLastPathComponent()
        do {
            try FileManager.default.createDirectory(
                at: directory,
                withIntermediateDirectories: true,
                attributes: [.posixPermissions: 0o700]
            )
            try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: directory.path)
            var legacyState: [String: Data] = [:]
            if FileManager.default.fileExists(atPath: privateStateURL.path) {
                let values = try privateStateURL.resourceValues(forKeys: [.isSymbolicLinkKey])
                guard values.isSymbolicLink != true else {
                    throw CocoaError(.fileReadUnsupportedScheme)
                }
                let attributes = try FileManager.default.attributesOfItem(atPath: privateStateURL.path)
                guard attributes[.type] as? FileAttributeType == .typeRegular else {
                    throw CocoaError(.fileReadUnsupportedScheme)
                }
                guard ((attributes[.size] as? NSNumber)?.intValue ?? 0) <= 8 * 1024 * 1024 + 128 else {
                    throw CocoaError(.fileReadTooLarge)
                }
                let storedData = try Data(contentsOf: privateStateURL)
                let plaintext = try LocalStateCipher.open(storedData, purpose: "browser-state")
                privateState = try JSONDecoder().decode(
                    [String: Data].self,
                    from: plaintext ?? storedData
                )
                try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: privateStateURL.path)
                if plaintext == nil { try savePrivateState() }
                for key in ["delta.bookmarks", "delta.history", "delta.downloads", "delta.openTabs"] {
                    defaults.removeObject(forKey: key)
                }
            } else {
                for key in ["delta.bookmarks", "delta.history", "delta.downloads"] {
                    if let data = defaults.data(forKey: key) { legacyState[key] = data }
                }
                if let tabs = defaults.stringArray(forKey: "delta.openTabs") {
                    legacyState["delta.openTabs"] = try JSONEncoder().encode(tabs)
                }
                privateState = legacyState
                if !legacyState.isEmpty { try savePrivateState() }
                for key in ["delta.bookmarks", "delta.history", "delta.downloads", "delta.openTabs"] {
                    defaults.removeObject(forKey: key)
                }
            }
        } catch {
            privateStateCanPersist = false
            NSLog("Delta could not load private browser state: %@", error.localizedDescription)
            privateState = [:]
        }
    }

    private func savePrivateState() throws {
        guard privateStateCanPersist else {
            throw CocoaError(.fileReadNoPermission)
        }
        let directory = privateStateURL.deletingLastPathComponent()
        let plaintext = try JSONEncoder().encode(privateState)
        guard plaintext.count <= 8 * 1024 * 1024 else {
            throw CocoaError(.fileWriteOutOfSpace)
        }
        try LocalStateCipher.seal(plaintext, purpose: "browser-state")
            .write(to: privateStateURL, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: privateStateURL.path)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: directory.path)
    }
}

@MainActor
final class BrowserWebCoordinator: NSObject, WKNavigationDelegate, WKUIDelegate, WKDownloadDelegate, WKScriptMessageHandler {
    weak var store: BrowserStore?
    weak var tab: BrowserTab?
    private var activeDownloads: [ObjectIdentifier: DownloadItem] = [:]
    private var safeBrowsingGeneration: UInt64 = 0

    init(store: BrowserStore, tab: BrowserTab) {
        self.store = store
        self.tab = tab
    }

    func installBlobDownloadHandler() {
        guard let webView = tab?.webView else { return }
        let downloadWorld = WKContentWorld.world(name: "DeltaBlobDownloads")
        webView.configuration.userContentController.removeScriptMessageHandler(
            forName: "deltaBlobDownload",
            contentWorld: downloadWorld
        )
        webView.configuration.userContentController.add(
            self,
            contentWorld: downloadWorld,
            name: "deltaBlobDownload"
        )

        let script = WKUserScript(source: """
        (() => {
          document.addEventListener('click', async (event) => {
            if (!event.isTrusted) return;
            const anchor = event.target && event.target.closest
              ? event.target.closest('a[download],a[href^="blob:"],button')
              : null;
            if (!anchor) return;
            let url = anchor.href || anchor.dataset?.href || '';
            if (!url || (!url.startsWith('blob:') && !anchor.hasAttribute('download'))) return;
            event.preventDefault();
            event.stopImmediatePropagation();
            try {
              const response = await fetch(url);
              if (!response.ok) throw new Error(`HTTP ${response.status}`);
              const blob = await response.blob();
              if (blob.size > 100 * 1024 * 1024) {
                throw new Error('The download exceeds Delta’s 100 MiB limit.');
              }
              const bytes = new Uint8Array(await blob.arrayBuffer());
              let binary = '';
              const chunkSize = 0x8000;
              for (let i = 0; i < bytes.length; i += chunkSize) {
                binary += String.fromCharCode.apply(null, bytes.subarray(i, i + chunkSize));
              }
              const name = anchor.download ||
                (anchor.getAttribute('aria-label') || 'Gemini-download')
                  .replace(/[\\\\\\\\/:*?\\"<>|]/g, '_').slice(0, 180);
              window.webkit.messageHandlers.deltaBlobDownload.postMessage({
                name: name,
                mimeType: blob.type || 'application/octet-stream',
                base64: btoa(binary)
              });
            } catch (error) {
              console.error('Delta could not download this file:', error);
            }
          }, true);
        })();
        """, injectionTime: .atDocumentStart, forMainFrameOnly: true, in: downloadWorld)
        webView.configuration.userContentController.addUserScript(script)
    }

    func userContentController(_ userContentController: WKUserContentController,
                               didReceive message: WKScriptMessage) {
        let maximumDownloadSize = 100 * 1024 * 1024
        guard message.name == "deltaBlobDownload",
              message.frameInfo.isMainFrame,
              let sourceURL = message.frameInfo.request.url,
              sourceURL.scheme == "https" || sourceURL.scheme == "http",
              let body = message.body as? [String: Any],
              let base64 = body["base64"] as? String,
              base64.utf8.count <= ((maximumDownloadSize + 2) / 3) * 4,
              let data = Data(base64Encoded: base64),
              data.count <= maximumDownloadSize,
              let store else { return }
        let rawName = (body["name"] as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? "Gemini-download"
        let name = Self.sanitizeDownloadFilename(rawName)
        let folder = BrowserPreferences.shared.downloadFolder
        let directory = URL(fileURLWithPath: folder, isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let destination = uniqueURL(directory: directory, filename: name)
            try data.write(to: destination, options: .atomic)
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: destination.path)
            store.updateDownload(DownloadItem(name: name, path: destination.path, progress: 1,
                                              isComplete: true, bytesWritten: Int64(data.count),
                                              expectedBytes: Int64(data.count)))
        } catch {
            store.updateDownload(DownloadItem(name: name,
                                              path: directory.appendingPathComponent(name).path,
                                              progress: 0, isComplete: false,
                                              error: error.localizedDescription))
        }
    }

    func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
        tab?.syncNavigationState()
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        guard let tab else { return }
        tab.syncNavigationState()
        if let pageTitle = webView.title, !pageTitle.isEmpty {
            tab.title = pageTitle
        } else {
            tab.title = webView.url?.host ?? "Страница"
        }
        tab.loadError = nil
        store?.recordVisit(tab)
        loadFavicon(for: tab)
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        tab?.syncNavigationState()
        handle(error)
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        tab?.syncNavigationState()
        handle(error)
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        guard let tab else { return }
        tab.isLoading = false
        tab.loadError = "Внутренний процесс WebKit завершился. Попробуйте перезагрузить страницу."
    }

    func webView(_ webView: WKWebView, decidePolicyFor navigationResponse: WKNavigationResponse,
                 decisionHandler: @escaping (WKNavigationResponsePolicy) -> Void) {
        if Self.shouldDownload(navigationResponse.response) {
            decisionHandler(.download)
        } else if navigationResponse.canShowMIMEType {
            decisionHandler(.allow)
        } else {
            decisionHandler(.download)
        }
    }

    private static func isAttachmentResponse(_ response: URLResponse) -> Bool {
        guard let httpResponse = response as? HTTPURLResponse,
              let disposition = httpResponse.value(forHTTPHeaderField: "Content-Disposition") else {
            return false
        }
        let dispositionType = disposition
            .split(separator: ";", maxSplits: 1)
            .first?
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
        return dispositionType == "attachment"
    }

    private static func shouldDownload(_ response: URLResponse) -> Bool {
        if isAttachmentResponse(response) { return true }
        guard let mime = response.mimeType?.lowercased() else { return false }
        return mime == "application/octet-stream"
            || mime == "application/zip"
            || mime == "application/x-zip-compressed"
            || mime == "application/gzip"
            || mime == "application/x-gzip"
            || mime == "application/pdf"
            || mime.hasPrefix("application/vnd.")
            || mime.hasPrefix("application/msword")
            || mime.hasPrefix("text/csv")
            || mime == "text/plain"
            || mime == "text/tab-separated-values"
            || mime == "application/json"
            || mime == "application/rtf"
    }

    func webView(_ webView: WKWebView, navigationResponse: WKNavigationResponse, didBecome download: WKDownload) {
        download.delegate = self
    }

    func webView(_ webView: WKWebView, navigationAction: WKNavigationAction,
                 didBecome download: WKDownload) {
        download.delegate = self
    }

    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
                 for navigationAction: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        if let url = navigationAction.request.url,
           Self.isGoogleAccountSignInURL(url) {
            Self.openGoogleAccountInSafari(url)
            return nil
        }
        guard !navigationAction.shouldPerformDownload,
              navigationAction.targetFrame == nil,
              let store else { return nil }
        store.newTab()
        guard let newTab = store.selectedTab else { return nil }
        newTab.webView.configuration.preferences.javaScriptCanOpenWindowsAutomatically = true
        return newTab.webView
    }

    func webView(_ webView: WKWebView, runOpenPanelWith parameters: WKOpenPanelParameters,
                 initiatedByFrame frame: WKFrameInfo,
                 completionHandler: @escaping ([URL]?) -> Void) {
        let panel = NSOpenPanel()
        panel.title = "Выберите файл для загрузки"
        panel.prompt = "Выбрать"
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = parameters.allowsMultipleSelection
        completionHandler(panel.runModal() == .OK ? panel.urls : nil)
    }

    func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) {
        tab?.syncNavigationState()
    }

    private var interstitialURL: URL?

    func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction,
                 preferences: WKWebpagePreferences,
                 decisionHandler: @escaping (WKNavigationActionPolicy, WKWebpagePreferences) -> Void) {
        safeBrowsingGeneration &+= 1
        let generation = safeBrowsingGeneration
        guard let url = navigationAction.request.url else {
            decisionHandler(.cancel, preferences)
            return
        }
        if navigationAction.shouldPerformDownload {
            decisionHandler(.download, preferences)
            return
        }
        if url.scheme?.lowercased() == "blob" {
            decisionHandler(.download, preferences)
            return
        }
        if url.scheme == "delta-safe" {
            decisionHandler(.cancel, preferences)
            if url.host == "proceed", let target = interstitialURL {
                interstitialURL = nil
                tab?.safeBrowsingOverrideURL = target
                webView.load(URLRequest(url: target))
            } else if url.host == "back" {
                interstitialURL = nil
                if webView.canGoBack { webView.goBack() } else { webView.loadHTMLString("", baseURL: nil) }
            }
            return
        }
        if Self.isGoogleAccountSignInURL(url) {
            decisionHandler(.cancel, preferences)
            Self.openGoogleAccountInSafari(url)
            return
        }
        if url.scheme == "https" || url.scheme == "http" {
            webView.customUserAgent = Self.isYouTubeStudioURL(url)
                ? Self.youtubeStudioUserAgent()
                : nil
        }
        if url.isFileURL {
            let fileURL = url.standardizedFileURL
            let explicitlyOpened = tab?.allowedLocalFileURL?.standardizedFileURL == fileURL
            let reloadingSameFile = webView.url?.standardizedFileURL == fileURL
            guard explicitlyOpened || reloadingSameFile,
                  ["html", "htm", "xhtml"].contains(fileURL.pathExtension.lowercased()) else {
                decisionHandler(.cancel, preferences)
                return
            }
            tab?.allowedLocalFileURL = nil
            preferences.allowsContentJavaScript = false
            decisionHandler(.allow, preferences)
            return
        }
        guard url.scheme?.lowercased() == "https" || url.scheme?.lowercased() == "http" ||
                url.absoluteString == "about:blank" else {
            decisionHandler(.cancel, preferences)
            return
        }
        preferences.allowsContentJavaScript = url.absoluteString != "about:blank"
        guard navigationAction.targetFrame?.isMainFrame != false,
              url.scheme == "http" || url.scheme == "https",
              let tab,
              BrowserPreferences.shared.safeBrowsingEnabled,
              tab.safeBrowsingOverrideURL != url else {
            if tab?.safeBrowsingOverrideURL == url { tab?.safeBrowsingOverrideURL = nil }
            decisionHandler(.allow, preferences)
            return
        }
        let configuredKey = BrowserPreferences.shared.safeBrowsingAPIKey
        let apiKey = ProcessInfo.processInfo.environment["DELTA_SAFE_BROWSING_API_KEY"]
            .flatMap { $0.isEmpty ? nil : $0 } ?? configuredKey
        guard !apiKey.isEmpty else {
            decisionHandler(.allow, preferences)
            return
        }
        decisionHandler(.cancel, preferences)
        Task {
            let threat = await SafeBrowsingChecker.shared.check(url, apiKey: apiKey)
            guard generation == safeBrowsingGeneration else { return }
            guard let threat else {
                tab.safeBrowsingOverrideURL = url
                webView.load(URLRequest(url: url))
                return
            }
            interstitialURL = url
            let escapedURL = Self.escapeHTML(url.absoluteString)
            let threatLabel = Self.escapeHTML(threat)
            let html = """
            <!doctype html><meta charset="utf-8"><meta name="viewport" content="width=device-width">
            <style>body{margin:0;background:#171214;color:#f8eeee;font:16px system-ui;display:grid;place-items:center;min-height:100vh}
            main{max-width:620px;padding:36px;border:1px solid #63333a;border-radius:20px;background:#24191c}
            h1{color:#ff737f}p{line-height:1.55;color:#e4d7da}code{overflow-wrap:anywhere;color:#ffc1c7}
            a{display:inline-block;margin:12px 10px 0 0;padding:12px 18px;border-radius:10px;background:#d83b4c;color:white;text-decoration:none}
            a.secondary{background:#49373b}</style><main><h1>Опасный сайт заблокирован</h1>
            <p>Delta Safe Browsing обнаружил угрозу: <b>\(threatLabel)</b>.</p><p><code>\(escapedURL)</code></p>
            <a href="delta-safe://back">Вернуться в безопасное место</a>
            <a class="secondary" href="delta-safe://proceed">Продолжить (небезопасно)</a></main>
            """
            webView.loadHTMLString(html, baseURL: nil)
        }
    }

    private static func escapeHTML(_ value: String) -> String {
        value.replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\"", with: "&quot;")
            .replacingOccurrences(of: "'", with: "&#39;")
    }

    private static func isGoogleAccountSignInURL(_ url: URL) -> Bool {
        guard let host = url.host?.lowercased() else { return false }
        return host == "accounts.google.com"
            || host == "accounts.youtube.com"
            || host == "accounts.googleusercontent.com"
            || host.hasPrefix("accounts.google.")
            || (host == "myaccount.google.com")
    }

    private static func openGoogleAccountInSafari(_ url: URL) {
        if let safari = NSWorkspace.shared.urlForApplication(
            withBundleIdentifier: "com.apple.Safari"
        ) {
            let configuration = NSWorkspace.OpenConfiguration()
            NSWorkspace.shared.open([url], withApplicationAt: safari, configuration: configuration)
            return
        }
        NSWorkspace.shared.open(url)
    }

    private static func youtubeStudioUserAgent() -> String {
        "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) "
            + "AppleWebKit/605.1.15 (KHTML, like Gecko) "
            + "Version/17.0 Safari/605.1.15"
    }

    private static func isYouTubeStudioURL(_ url: URL) -> Bool {
        guard let host = url.host?.lowercased() else { return false }
        return host == "studio.youtube.com"
            || host.hasSuffix(".studio.youtube.com")
            || host == "youtube.com"
            || host.hasSuffix(".youtube.com")
            || host == "youtu.be"
    }

    func download(_ download: WKDownload, decideDestinationUsing response: URLResponse,
                  suggestedFilename: String, completionHandler: @escaping (URL?) -> Void) {
        let lastPathComponent = URL(fileURLWithPath: suggestedFilename).lastPathComponent
        let filename = lastPathComponent.isEmpty || lastPathComponent == "." || lastPathComponent == ".."
            ? "download" : lastPathComponent
        let folder = BrowserPreferences.shared.downloadFolder
        let directory = URL(fileURLWithPath: folder, isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        } catch {
            store?.updateDownload(DownloadItem(
                name: filename,
                path: directory.appendingPathComponent(filename).path,
                progress: 0,
                isComplete: false,
                error: error.localizedDescription
            ))
            completionHandler(nil)
            return
        }
        let destination = uniqueURL(directory: directory, filename: filename)
        let item = DownloadItem(name: filename, path: destination.path, progress: 0, isComplete: false)
        activeDownloads[ObjectIdentifier(download)] = item
        store?.updateDownload(item)
        completionHandler(destination)
    }

    func download(_ download: WKDownload, didWriteData bytesWritten: Int64, totalBytesWritten: Int64,
                  totalBytesExpectedToWrite: Int64) {
        let key = ObjectIdentifier(download)
        guard var item = activeDownloads[key] else { return }
        item.progress = totalBytesExpectedToWrite > 0
            ? min(1, Double(totalBytesWritten) / Double(totalBytesExpectedToWrite))
            : 0
        item.bytesWritten = totalBytesWritten
        item.expectedBytes = totalBytesExpectedToWrite
        store?.updateDownload(item)
    }

    func downloadDidFinish(_ download: WKDownload) {
        let key = ObjectIdentifier(download)
        guard var item = activeDownloads.removeValue(forKey: key) else { return }
        item.progress = 1
        item.isComplete = true
        store?.updateDownload(item)
    }

    func download(_ download: WKDownload, didFailWithError error: Error, resumeData: Data?) {
        let key = ObjectIdentifier(download)
        guard var item = activeDownloads.removeValue(forKey: key) else { return }
        item.error = error.localizedDescription
        store?.updateDownload(item)
    }

    private func handle(_ error: Error) {
        tab?.syncNavigationState()
        if let tab { store?.handleNavigationFailure(error, in: tab) }
    }

    private func uniqueURL(directory: URL, filename: String) -> URL {
        let base = URL(fileURLWithPath: filename).deletingPathExtension().lastPathComponent
        let ext = URL(fileURLWithPath: filename).pathExtension
        var candidate = directory.appendingPathComponent(filename)
        var index = 2
        while FileManager.default.fileExists(atPath: candidate.path) {
            candidate = directory.appendingPathComponent("\(base) (\(index))").appendingPathExtension(ext)
            index += 1
        }
        return candidate
    }

    private static func sanitizeDownloadFilename(_ filename: String) -> String {
        let invalid = CharacterSet(charactersIn: "/\\:*?\"<>|")
        let cleaned = filename.components(separatedBy: invalid).joined(separator: "_")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let name = cleaned.isEmpty || cleaned == "." || cleaned == ".." ? "Gemini-download" : cleaned
        return String(name.prefix(180))
    }

    private func loadFavicon(for tab: BrowserTab) {
        guard let host = tab.webView.url?.host else { return }
        let faviconURL = URL(string: "https://\(host)/favicon.ico")!
        URLSession.shared.dataTask(with: faviconURL) { data, _, _ in
            guard let data, let image = NSImage(data: data) else { return }
            Task { @MainActor in tab.favicon = image }
        }.resume()
    }
}
