import AppKit
import Foundation

struct InstallerArguments {
    let archive: URL
    let target: URL
    let processID: pid_t

    init(arguments: [String]) throws {
        guard arguments.count == 6,
              arguments[0] == "--archive",
              arguments[2] == "--target",
              arguments[4] == "--pid",
              let processID = pid_t(arguments[5]),
              processID > 0 else {
            throw InstallerError.invalidArguments
        }
        archive = URL(fileURLWithPath: arguments[1]).standardizedFileURL
        target = URL(fileURLWithPath: arguments[3]).standardizedFileURL
        self.processID = processID
    }
}

enum InstallerError: LocalizedError {
    case invalidArguments
    case appNotStopped
    case targetNotWritable
    case archiveMissing
    case unsafeArchive
    case appMissing
    case wrongBundle
    case replacementFailed(String)

    var errorDescription: String? {
        switch self {
        case .invalidArguments: return "Параметры установщика обновления некорректны."
        case .appNotStopped: return "Delta не завершилась. Обновление не установлено."
        case .targetNotWritable: return "Нет прав для обновления этой папки. Переместите Delta в папку «Программы» пользователя."
        case .archiveMissing: return "Архив обновления не найден."
        case .unsafeArchive: return "Архив обновления содержит небезопасные или неподдерживаемые пути."
        case .appMissing: return "В архиве отсутствует Delta.app."
        case .wrongBundle: return "Архив содержит не приложение Delta."
        case let .replacementFailed(message): return "Не удалось заменить Delta: \(message)"
        }
    }
}

func showError(_ message: String) {
    let alert = NSAlert()
    alert.messageText = "Не удалось обновить Delta"
    alert.informativeText = message
    alert.alertStyle = .warning
    alert.addButton(withTitle: "OK")
    alert.runModal()
}

func readUInt16(_ data: Data, at offset: Int) -> UInt16? {
    guard offset >= 0, offset + 2 <= data.count else { return nil }
    return UInt16(data[offset]) | (UInt16(data[offset + 1]) << 8)
}

func readUInt32(_ data: Data, at offset: Int) -> UInt32? {
    guard offset >= 0, offset + 4 <= data.count else { return nil }
    return UInt32(data[offset]) |
        (UInt32(data[offset + 1]) << 8) |
        (UInt32(data[offset + 2]) << 16) |
        (UInt32(data[offset + 3]) << 24)
}

func validateArchive(at url: URL) throws {
    let fileSize = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
    guard fileSize >= 22, fileSize <= 100 * 1024 * 1024 else {
        throw InstallerError.unsafeArchive
    }
    let data = try Data(contentsOf: url, options: .mappedIfSafe)
    let searchStart = max(0, data.count - 65_557)
    var endRecord: Int?
    for offset in stride(from: data.count - 22, through: searchStart, by: -1) {
        if readUInt32(data, at: offset) == 0x0605_4b50,
           let commentLength = readUInt16(data, at: offset + 20),
           offset + 22 + Int(commentLength) <= data.count {
            endRecord = offset
            break
        }
    }
    guard let endRecord,
          readUInt16(data, at: endRecord + 4) == 0,
          readUInt16(data, at: endRecord + 6) == 0,
          let diskEntryCount = readUInt16(data, at: endRecord + 8),
          let entryCount = readUInt16(data, at: endRecord + 10),
          diskEntryCount == entryCount, entryCount > 0, entryCount <= 10_000,
          let centralSize = readUInt32(data, at: endRecord + 12),
          let centralOffset = readUInt32(data, at: endRecord + 16),
          centralSize != UInt32.max, centralOffset != UInt32.max,
          Int(centralOffset) + Int(centralSize) <= endRecord else {
        throw InstallerError.unsafeArchive
    }

    var cursor = Int(centralOffset)
    let centralEnd = cursor + Int(centralSize)
    var paths = Set<String>()
    var totalUncompressedSize: UInt64 = 0
    for _ in 0..<entryCount {
        guard readUInt32(data, at: cursor) == 0x0201_4b50,
              let flags = readUInt16(data, at: cursor + 8),
              flags & 0x0001 == 0,
              let compressedSize = readUInt32(data, at: cursor + 20),
              let uncompressedSize = readUInt32(data, at: cursor + 24),
              let nameLength = readUInt16(data, at: cursor + 28),
              let extraLength = readUInt16(data, at: cursor + 30),
              let entryCommentLength = readUInt16(data, at: cursor + 32),
              let externalAttributes = readUInt32(data, at: cursor + 38),
              let localHeaderOffset = readUInt32(data, at: cursor + 42) else {
            throw InstallerError.unsafeArchive
        }
        guard compressedSize != UInt32.max, localHeaderOffset != UInt32.max else {
            throw InstallerError.unsafeArchive
        }
        let nameStart = cursor + 46
        let nameEnd = nameStart + Int(nameLength)
        let entryEnd = nameEnd + Int(extraLength) + Int(entryCommentLength)
        guard nameLength > 0, entryEnd <= centralEnd, uncompressedSize != UInt32.max,
              let name = String(data: data[nameStart..<nameEnd], encoding: .utf8),
              !name.hasPrefix("/"), !name.contains("\\"), !name.contains("\0") else {
            throw InstallerError.unsafeArchive
        }

        let normalizedName = name.hasSuffix("/") ? String(name.dropLast()) : name
        let components = normalizedName.split(separator: "/", omittingEmptySubsequences: false)
        guard !components.isEmpty, components.first == "Delta.app",
              components.allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." }),
              !(components.count == 1 && !name.hasSuffix("/")),
              paths.insert(normalizedName.lowercased()).inserted else {
            throw InstallerError.unsafeArchive
        }

        let localOffset = Int(localHeaderOffset)
        guard readUInt32(data, at: localOffset) == 0x0403_4b50,
              let localFlags = readUInt16(data, at: localOffset + 6),
              localFlags & 0x0001 == 0,
              let localNameLength = readUInt16(data, at: localOffset + 26),
              let localExtraLength = readUInt16(data, at: localOffset + 28) else {
            throw InstallerError.unsafeArchive
        }
        let localNameStart = localOffset + 30
        let localNameEnd = localNameStart + Int(localNameLength)
        let localDataStart = localNameEnd + Int(localExtraLength)
        guard localNameEnd <= Int(centralOffset),
              let localName = String(data: data[localNameStart..<localNameEnd], encoding: .utf8),
              localName == name,
              localDataStart + Int(compressedSize) <= Int(centralOffset) else {
            throw InstallerError.unsafeArchive
        }

        let unixMode = UInt16((externalAttributes >> 16) & 0xffff)
        let fileType = unixMode & 0xf000
        guard fileType != 0xa000,
              fileType == 0 || fileType == 0x8000 || fileType == 0x4000 else {
            throw InstallerError.unsafeArchive
        }
        totalUncompressedSize += UInt64(uncompressedSize)
        guard totalUncompressedSize <= 500 * 1024 * 1024 else {
            throw InstallerError.unsafeArchive
        }
        cursor = entryEnd
    }
    guard cursor == centralEnd else { throw InstallerError.unsafeArchive }
}

func run(_ arguments: InstallerArguments) throws {
    let fileManager = FileManager.default
    defer { try? fileManager.removeItem(at: arguments.archive) }
    guard fileManager.fileExists(atPath: arguments.archive.path) else {
        throw InstallerError.archiveMissing
    }
    try validateArchive(at: arguments.archive)

    let parent = arguments.target.deletingLastPathComponent()
    guard fileManager.isWritableFile(atPath: parent.path) else {
        throw InstallerError.targetNotWritable
    }

    let deadline = Date().addingTimeInterval(120)
    while kill(arguments.processID, 0) == 0, Date() < deadline {
        Thread.sleep(forTimeInterval: 0.25)
    }
    guard kill(arguments.processID, 0) != 0, errno == ESRCH else {
        throw InstallerError.appNotStopped
    }

    let staging = parent.appendingPathComponent(".Delta-update-\(UUID().uuidString)", isDirectory: true)
    try fileManager.createDirectory(at: staging, withIntermediateDirectories: false)
    defer { try? fileManager.removeItem(at: staging) }

    let ditto = Process()
    ditto.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
    ditto.arguments = ["-x", "-k", arguments.archive.path, staging.path]
    try ditto.run()
    ditto.waitUntilExit()
    guard ditto.terminationStatus == 0 else {
        throw InstallerError.replacementFailed("Архив не удалось распаковать.")
    }

    let extractedApp = staging.appendingPathComponent("Delta.app", isDirectory: true)
    var isDirectory: ObjCBool = false
    guard fileManager.fileExists(atPath: extractedApp.path, isDirectory: &isDirectory), isDirectory.boolValue else {
        throw InstallerError.appMissing
    }

    let infoURL = extractedApp.appendingPathComponent("Contents/Info.plist")
    guard let info = NSDictionary(contentsOf: infoURL) as? [String: Any],
          info["CFBundleIdentifier"] as? String == "com.delta.browser",
          let executable = info["CFBundleExecutable"] as? String,
          fileManager.isExecutableFile(atPath: extractedApp.appendingPathComponent("Contents/MacOS/\(executable)").path) else {
        throw InstallerError.wrongBundle
    }
    let architectureCheck = Process()
    architectureCheck.executableURL = URL(fileURLWithPath: "/usr/bin/lipo")
    architectureCheck.arguments = [
        extractedApp.appendingPathComponent("Contents/MacOS/\(executable)").path,
        "-verify_arch",
        "x86_64"
    ]
    try architectureCheck.run()
    architectureCheck.waitUntilExit()
    guard architectureCheck.terminationStatus == 0 else {
        throw InstallerError.wrongBundle
    }

    let backup = parent.appendingPathComponent(".Delta-backup-\(UUID().uuidString)", isDirectory: true)
    do {
        try fileManager.moveItem(at: arguments.target, to: backup)
        do {
            try fileManager.moveItem(at: extractedApp, to: arguments.target)
        } catch {
            try? fileManager.moveItem(at: backup, to: arguments.target)
            throw error
        }
        try fileManager.removeItem(at: backup)
    } catch {
        throw InstallerError.replacementFailed(error.localizedDescription)
    }

    let launcher = Process()
    launcher.executableURL = URL(fileURLWithPath: "/usr/bin/open")
    launcher.arguments = ["-n", arguments.target.path]
    try launcher.run()
    launcher.waitUntilExit()
    guard launcher.terminationStatus == 0 else {
        throw InstallerError.replacementFailed("Обновлённую Delta не удалось запустить.")
    }
}

do {
    let arguments = try InstallerArguments(arguments: Array(CommandLine.arguments.dropFirst()))
    try run(arguments)
} catch {
    showError(error.localizedDescription)
    exit(EXIT_FAILURE)
}
