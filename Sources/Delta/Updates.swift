import AppKit
import Combine
import CryptoKit
import Foundation
import Network

struct DeltaRelease: Decodable {
    struct Asset: Decodable {
        let name: String
        let browserDownloadURL: URL

        enum CodingKeys: String, CodingKey {
            case name
            case browserDownloadURL = "browser_download_url"
        }
    }

    let tagName: String
    let name: String?
    let body: String?
    let draft: Bool
    let prerelease: Bool
    let assets: [Asset]

    enum CodingKeys: String, CodingKey {
        case tagName = "tag_name"
        case name, body, draft, prerelease, assets
    }
}

@MainActor
final class UpdateManager: ObservableObject {
    enum State {
        case idle
        case checking
        case current
        case available(version: String, archiveURL: URL, checksumURL: URL)
        case downloading
        case installing
        case failed(String)
    }

    static let shared = UpdateManager()

    @Published private(set) var state: State = .idle
    @Published private(set) var updateStatus = ""

    private let repository = "danielkrvideo-stack/Delta"
    private let archiveName = "Delta-macos-intel.zip"
    private let session: URLSession
    private let networkMonitor = NWPathMonitor()
    private let networkMonitorQueue = DispatchQueue(label: "com.delta.browser.updates.network")
    private var midnightTimer: Timer?
    private var pendingAutomaticInstall = false
    private var networkIsAvailable = false

    private init() {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 20
        configuration.timeoutIntervalForResource = 300
        session = URLSession(configuration: configuration)
        startAutomaticUpdateServices()
    }

    var availableVersion: String? {
        guard case let .available(version, _, _) = state else { return nil }
        return version
    }

    var isBusy: Bool {
        switch state {
        case .checking, .downloading, .installing: return true
        default: return false
        }
    }

    func checkForUpdates(showStatus: Bool = false, allowAutomaticInstall: Bool = false) async {
        guard !isBusy else { return }
        state = .checking
        if showStatus { updateStatus = "Проверка обновлений…" }

        do {
            let url = URL(string: "https://api.github.com/repos/\(repository)/releases/latest")!
            var request = URLRequest(url: url)
            request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
            request.setValue("Delta-macOS", forHTTPHeaderField: "User-Agent")
            let (data, response) = try await session.data(for: request)
            guard let http = response as? HTTPURLResponse else {
                throw UpdateError.invalidResponse
            }
            guard let responseURL = http.url, isTrustedGitHubURL(responseURL) else {
                throw UpdateError.downloadFailed
            }
            guard data.count <= 2 * 1024 * 1024 else { throw UpdateError.invalidResponse }
            if http.statusCode == 404 {
                state = .current
                updateStatus = "Пока нет опубликованных релизов."
                return
            }
            guard (200..<300).contains(http.statusCode) else {
                throw UpdateError.server("GitHub вернул HTTP \(http.statusCode).")
            }

            let release = try JSONDecoder().decode(DeltaRelease.self, from: data)
            guard !release.draft, !release.prerelease,
                  let latestVersion = SemanticVersion(release.tagName) else {
                throw UpdateError.invalidRelease
            }
            let currentVersionString = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0.1.0"
            guard let currentVersion = SemanticVersion(currentVersionString) else {
                throw UpdateError.invalidVersion
            }
            guard latestVersion > currentVersion else {
                state = .current
                updateStatus = "Установлена последняя версия."
                return
            }

            guard let archive = release.assets.first(where: { $0.name == archiveName }),
                  let checksum = release.assets.first(where: { $0.name == archiveName + ".sha256" }),
                  isTrustedGitHubURL(archive.browserDownloadURL),
                  isTrustedGitHubURL(checksum.browserDownloadURL) else {
                throw UpdateError.missingAssets
            }
            state = .available(
                version: latestVersion.description,
                archiveURL: archive.browserDownloadURL,
                checksumURL: checksum.browserDownloadURL
            )
            updateStatus = "Доступно обновление \(latestVersion)."
            if allowAutomaticInstall && BrowserPreferences.shared.automaticUpdates {
                pendingAutomaticInstall = false
                await installUpdate()
            }
        } catch {
            NSLog("Delta update check failed: %@", error.localizedDescription)
            state = .failed(error.localizedDescription)
            updateStatus = error.localizedDescription
        }
    }

    func installUpdate() async {
        guard case let .available(version, archiveURL, checksumURL) = state else { return }
        state = .downloading
        updateStatus = "Скачивание обновления \(version)…"

        do {
            let (checksumFile, _) = try await downloadLimited(
                from: checksumURL,
                maximumSize: 4096,
                sizeError: .invalidChecksum
            )
            defer { try? FileManager.default.removeItem(at: checksumFile) }
            guard let checksumText = String(data: try Data(contentsOf: checksumFile), encoding: .utf8) else {
                throw UpdateError.invalidChecksum
            }
            let checksumFields = checksumText.split(whereSeparator: \.isWhitespace)
            guard let expectedHash = checksumFields.first?
                .lowercased(),
                  expectedHash.count == 64,
                  expectedHash.allSatisfy(\.isHexDigit),
                  checksumFields.count < 2 || checksumFields[1] == Substring(archiveName) else {
                throw UpdateError.invalidChecksum
            }

            let (archiveURLOnDisk, _) = try await downloadLimited(
                from: archiveURL,
                maximumSize: 100 * 1024 * 1024,
                sizeError: .invalidArchiveSize
            )
            var installerOwnsArchive = false
            defer {
                if !installerOwnsArchive {
                    try? FileManager.default.removeItem(at: archiveURLOnDisk)
                }
            }
            let archiveData = try Data(contentsOf: archiveURLOnDisk, options: .mappedIfSafe)
            let actualHash = SHA256.hash(data: archiveData).map { String(format: "%02x", $0) }.joined()
            guard actualHash == expectedHash else {
                throw UpdateError.checksumMismatch
            }

            let installerURL = Bundle.main.bundleURL
                .appendingPathComponent("Contents/MacOS/DeltaUpdateInstaller")
            guard FileManager.default.isExecutableFile(atPath: installerURL.path) else {
                throw UpdateError.installerMissing
            }

            let process = Process()
            process.executableURL = installerURL
            process.arguments = [
                "--archive", archiveURLOnDisk.path,
                "--target", Bundle.main.bundleURL.path,
                "--pid", String(ProcessInfo.processInfo.processIdentifier)
            ]
            try process.run()
            installerOwnsArchive = true
            state = .installing
            updateStatus = "Delta завершится и откроется после установки обновления."
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) {
                NSApp.terminate(nil)
            }
        } catch {
            NSLog("Delta update installation failed: %@", error.localizedDescription)
            state = .failed(error.localizedDescription)
            updateStatus = error.localizedDescription
        }
    }

    private func isTrustedGitHubURL(_ url: URL) -> Bool {
        isTrustedGitHubURLValue(url)
    }

    private func startAutomaticUpdateServices() {
        scheduleNextMidnightCheck()

        networkMonitor.pathUpdateHandler = { [weak self] path in
            let available = path.status == .satisfied
            Task { @MainActor [weak self] in
                guard let self else { return }
                let becameAvailable = available && !self.networkIsAvailable
                self.networkIsAvailable = available
                guard becameAvailable,
                      self.pendingAutomaticInstall,
                      BrowserPreferences.shared.automaticUpdates else { return }
                await self.checkForUpdates(showStatus: false, allowAutomaticInstall: true)
            }
        }
        networkMonitor.start(queue: networkMonitorQueue)
    }

    private func scheduleNextMidnightCheck() {
        midnightTimer?.invalidate()
        let calendar = Calendar(identifier: .gregorian)
        let components = DateComponents(hour: 0, minute: 0, second: 0)
        guard let midnight = calendar.nextDate(
            after: Date(),
            matching: components,
            matchingPolicy: .nextTime,
            repeatedTimePolicy: .first,
            direction: .forward
        ) else { return }
        let interval = max(1, midnight.timeIntervalSinceNow)
        midnightTimer = Timer.scheduledTimer(withTimeInterval: interval, repeats: false) { [weak self] _ in
            guard let self else { return }
            Task { @MainActor [weak self] in
                guard let self else { return }
                guard BrowserPreferences.shared.automaticUpdates else {
                    self.scheduleNextMidnightCheck()
                    return
                }
                self.pendingAutomaticInstall = true
                await self.checkForUpdates(showStatus: false, allowAutomaticInstall: true)
                self.scheduleNextMidnightCheck()
            }
        }
        RunLoop.main.add(midnightTimer!, forMode: .common)
    }

    private func downloadLimited(from url: URL, maximumSize: Int64,
                                 sizeError: UpdateError) async throws -> (URL, URLResponse) {
        let downloader = LimitedDownloadDelegate(maximumSize: maximumSize, sizeError: sizeError) { response in
            guard let responseURL = response.url, isTrustedGitHubURLValue(responseURL),
                  let http = response as? HTTPURLResponse,
                  (200..<300).contains(http.statusCode) else {
                throw UpdateError.downloadFailed
            }
        }
        return try await downloader.download(from: url)
    }
}

private func isTrustedGitHubURLValue(_ url: URL) -> Bool {
    guard url.scheme?.lowercased() == "https",
          url.user == nil, url.password == nil,
          url.port == nil || url.port == 443,
          let host = url.host?.lowercased() else { return false }
    return host == "api.github.com" ||
        host == "github.com" ||
        host == "objects.githubusercontent.com" ||
        host == "release-assets.githubusercontent.com"
}

private final class LimitedDownloadDelegate: NSObject, URLSessionDownloadDelegate {
    private let maximumSize: Int64
    private let sizeError: UpdateError
    private let validateResponse: (URLResponse) throws -> Void
    private var continuation: CheckedContinuation<(URL, URLResponse), Error>?
    private var session: URLSession?
    private var downloadedFile: URL?
    private var downloadResponse: URLResponse?
    private var failure: Error?

    init(maximumSize: Int64, sizeError: UpdateError,
         validateResponse: @escaping (URLResponse) throws -> Void) {
        self.maximumSize = maximumSize
        self.sizeError = sizeError
        self.validateResponse = validateResponse
    }

    func download(from url: URL) async throws -> (URL, URLResponse) {
        try await withCheckedThrowingContinuation { continuation in
            self.continuation = continuation
            let session = URLSession(configuration: .ephemeral, delegate: self, delegateQueue: nil)
            self.session = session
            session.downloadTask(with: url).resume()
        }
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask,
                    didWriteData bytesWritten: Int64, totalBytesWritten: Int64,
                    totalBytesExpectedToWrite: Int64) {
        if totalBytesWritten > maximumSize || totalBytesExpectedToWrite > maximumSize {
            failure = sizeError
            downloadTask.cancel()
        }
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask,
                    didFinishDownloadingTo location: URL) {
        guard failure == nil, let response = downloadTask.response else { return }
        do {
            try validateResponse(response)
            let size = try location.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
            guard size > 0, Int64(size) <= maximumSize else {
                throw sizeError
            }
            let destination = FileManager.default.temporaryDirectory
                .appendingPathComponent("Delta-download-\(UUID().uuidString)")
            try FileManager.default.moveItem(at: location, to: destination)
            downloadedFile = destination
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: destination.path)
            downloadResponse = response
        } catch {
            failure = error
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        defer { session.finishTasksAndInvalidate() }
        if let failure {
            if let downloadedFile { try? FileManager.default.removeItem(at: downloadedFile) }
            continuation?.resume(throwing: failure)
        } else if let error {
            continuation?.resume(throwing: error)
        } else if let downloadedFile, let downloadResponse {
            continuation?.resume(returning: (downloadedFile, downloadResponse))
        } else {
            continuation?.resume(throwing: UpdateError.downloadFailed)
        }
        continuation = nil
        self.session = nil
    }
}

private struct SemanticVersion: Comparable, CustomStringConvertible {
    let major: Int
    let minor: Int
    let patch: Int

    init?(_ rawValue: String) {
        let clean = rawValue.trimmingCharacters(in: CharacterSet(charactersIn: "vV"))
        let components = clean.split(separator: ".", omittingEmptySubsequences: false)
        guard (2...3).contains(components.count),
              let major = Int(components[0]),
              let minor = Int(components[1]),
              components.dropFirst(2).first.map({ Int($0) != nil }) ?? true else { return nil }
        self.major = major
        self.minor = minor
        self.patch = components.count == 3 ? Int(components[2])! : 0
    }

    var description: String { "\(major).\(minor).\(patch)" }

    static func < (lhs: Self, rhs: Self) -> Bool {
        (lhs.major, lhs.minor, lhs.patch) < (rhs.major, rhs.minor, rhs.patch)
    }
}

private enum UpdateError: LocalizedError {
    case invalidResponse
    case server(String)
    case invalidRelease
    case invalidVersion
    case missingAssets
    case invalidChecksum
    case checksumMismatch
    case downloadFailed
    case invalidArchiveSize
    case installerMissing

    var errorDescription: String? {
        switch self {
        case .invalidResponse: return "Сервер обновлений вернул некорректный ответ."
        case let .server(message): return message
        case .invalidRelease: return "Не удалось прочитать версию релиза Delta."
        case .invalidVersion: return "Текущая версия Delta указана некорректно."
        case .missingAssets: return "В релизе отсутствует архив обновления для Intel Mac."
        case .invalidChecksum: return "Файл контрольной суммы обновления повреждён."
        case .checksumMismatch: return "Контрольная сумма обновления не совпала. Установка отменена."
        case .downloadFailed: return "Не удалось скачать обновление."
        case .invalidArchiveSize: return "Размер архива обновления недопустим."
        case .installerMissing: return "В приложении не найден установщик обновлений. Пересоберите Delta."
        }
    }
}
