import Foundation

/// Device-local persistence as one JSON document, written atomically and
/// protected by iOS data protection. Small by design: a school year of data
/// is well under a megabyte.
///
/// The file lives in the App Group container so the app, its widgets and the
/// Melden control share it. All writes go through `update`, which reads the
/// current file under an `NSFileCoordinator` lock and applies the change, so
/// a Meldung logged from the Lock Screen is never overwritten by the app.
public nonisolated struct LocalStore: Sendable {
    public enum LoadError: Error, Sendable {
        case unreadable(underlying: any Error, backup: URL?)
        case newerSchema(Int)
    }

    public let url: URL
    /// `false` when the App Group is unavailable (some sideloading tools strip it);
    /// the app then keeps its data privately and widgets show a hint instead.
    public let isShared: Bool

    public init(url: URL, isShared: Bool = false) {
        self.url = url
        self.isShared = isShared
    }

    /// The shared store, migrating the file from the app's private container
    /// the first time the App Group is available.
    public static func standard() throws -> LocalStore {
        let privateURL = try privateFolder().appending(path: "data.json")
        guard let group = AppGroup.containerURL else {
            return LocalStore(url: privateURL)
        }
        let folder = group.appending(path: "MeldePlanner", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let sharedURL = folder.appending(path: "data.json")
        let fm = FileManager.default
        if !fm.fileExists(atPath: sharedURL.path(percentEncoded: false)),
           fm.fileExists(atPath: privateURL.path(percentEncoded: false)) {
            try fm.copyItem(at: privateURL, to: sharedURL)
            try? fm.removeItem(at: privateURL)
        }
        removeLeftovers(in: [privateURL.deletingLastPathComponent(), folder])
        return LocalStore(url: sharedURL, isShared: true)
    }

    /// For widgets and intents: the shared store only, `nil` without the App Group.
    public static func sharedIfAvailable() -> LocalStore? {
        guard let group = AppGroup.containerURL else { return nil }
        return LocalStore(url: group.appending(path: "MeldePlanner/data.json"), isShared: true)
    }

    /// Deleted entries must not live on in old copies (privacy policy): the pre-App-Group
    /// copy goes at once, copies of an unreadable file after 30 days.
    public static func removeLeftovers(in folders: [URL], now: Date = Date()) {
        let fm = FileManager.default
        for folder in folders {
            try? fm.removeItem(at: folder.appending(path: "data-before-app-group.json"))
            let files = (try? fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
            for file in files where file.lastPathComponent.hasPrefix("data-unreadable-") {
                let stamp = Double(file.deletingPathExtension().lastPathComponent.dropFirst("data-unreadable-".count)) ?? 0
                if now.timeIntervalSince1970 - stamp > 30 * 24 * 3600 { try? fm.removeItem(at: file) }
            }
        }
    }

    private static func privateFolder() throws -> URL {
        let base = try FileManager.default.url(
            for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true
        )
        let folder = base.appending(path: "MeldePlanner", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }

    public func load() throws(LoadError) -> AppData {
        var result: Result<AppData, LoadError> = .failure(.unreadable(underlying: CocoaError(.fileReadUnknown), backup: nil))
        if let error = coordinate(writing: false, { url in result = Self.read(url) }) {
            throw LoadError.unreadable(underlying: error, backup: nil)
        }
        return try result.get()
    }

    /// The newest copy kept from an unreadable `data.json`, if there is one.
    public func latestBackup() -> URL? {
        let folder = url.deletingLastPathComponent()
        let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        return files
            .filter { $0.lastPathComponent.hasPrefix("data-unreadable-") }
            .max { $0.lastPathComponent < $1.lastPathComponent }
    }

    /// Replaces an unreadable file with an empty one. Refuses when the file is readable now,
    /// has a newer schema, or no kept copy holds exactly its bytes, so nothing is lost.
    public func startFresh() throws {
        var outcome: Result<Void, any Error> = .failure(CocoaError(.fileWriteUnknown))
        let failure = coordinate(writing: true) { url in
            guard case .failure(.unreadable(_, let backup?)) = Self.read(url),
                  let current = try? Data(contentsOf: url),
                  (try? Data(contentsOf: backup)) == current else {
                return
            }
            outcome = Result { try Self.write(AppData(), to: url) }
        }
        if let failure { outcome = .failure(failure) }
        try outcome.get()
    }

    /// Reads the latest file, applies `change` and writes it back, all under
    /// one coordinated write so concurrent writers (app, widget) serialize.
    /// What changed is stamped for sync; merging data that came from
    /// Sync passes `stamping: false`, since those items keep their own times.
    @discardableResult
    public func update(stamping: Bool = true, _ change: (inout AppData) -> Void) throws -> AppData {
        var outcome: Result<AppData, any Error> = .failure(CocoaError(.fileWriteUnknown))
        let failure = coordinate(writing: true) { url in
            do {
                var data: AppData
                switch Self.read(url) {
                case .success(let current): data = current
                // An unreadable file or one from a newer app version is never overwritten here.
                case .failure(let error): throw error
                }
                let before = data
                change(&data)
                if stamping { SyncMerge.record(from: before, to: &data, at: Date()) }
                try Self.write(data, to: url)
                outcome = .success(data)
            } catch {
                outcome = .failure(error)
            }
        }
        if let failure { outcome = .failure(failure) }
        return try outcome.get()
    }

    /// Overwrites the file. Only for tests and recovery; normal code uses `update`.
    public func save(_ appData: AppData) throws {
        var outcome: Result<Void, any Error> = .failure(CocoaError(.fileWriteUnknown))
        let failure = coordinate(writing: true) { url in
            outcome = Result { try Self.write(appData, to: url) }
        }
        if let failure { outcome = .failure(failure) }
        try outcome.get()
    }

    /// Runs `body` under the file coordinator; returns the coordinator's error when `body` did not run.
    private func coordinate(writing: Bool, _ body: (URL) -> Void) -> NSError? {
        let coordinator = NSFileCoordinator()
        var error: NSError?
        if writing {
            coordinator.coordinate(writingItemAt: url, options: [], error: &error, byAccessor: body)
        } else {
            coordinator.coordinate(readingItemAt: url, options: [], error: &error, byAccessor: body)
        }
        return error
    }

    private static func read(_ url: URL) -> Result<AppData, LoadError> {
        guard FileManager.default.fileExists(atPath: url.path(percentEncoded: false)) else {
            return .success(AppData())
        }
        // A file that can't be read (I/O, data protection) is not corrupt: report it without a backup.
        let raw: Data
        do {
            raw = try Data(contentsOf: url)
        } catch {
            return .failure(.unreadable(underlying: error, backup: nil))
        }
        do {
            var decoded = try decoder().decode(AppData.self, from: raw)
            if decoded.schemaVersion > AppData.currentSchemaVersion {
                return .failure(.newerSchema(decoded.schemaVersion))
            }
            // Older files are migrated in memory; the next write stores the current version.
            decoded.schemaVersion = AppData.currentSchemaVersion
            return .success(decoded)
        } catch {
            // Keep the unreadable file instead of overwriting the student's data.
            return .failure(.unreadable(underlying: error, backup: backupCorruptFile(url, raw: raw)))
        }
    }

    private static func write(_ appData: AppData, to url: URL) throws {
        let data = try encoder().encode(appData)
        try data.write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }

    private static func backupCorruptFile(_ url: URL, raw: Data) -> URL? {
        let folder = url.deletingLastPathComponent()
        let existing = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        if let same = existing.first(where: { $0.lastPathComponent.hasPrefix("data-unreadable-") && (try? Data(contentsOf: $0)) == raw }) {
            return same
        }
        let stamp = Int(Date().timeIntervalSince1970)
        let backup = url.deletingLastPathComponent().appending(path: "data-unreadable-\(stamp).json")
        return (try? FileManager.default.copyItem(at: url, to: backup)) != nil ? backup : nil
    }

    private static func encoder() -> JSONEncoder {
        let e = JSONEncoder()
        e.dateEncodingStrategy = .iso8601
        e.outputFormatting = [.sortedKeys]
        return e
    }

    private static func decoder() -> JSONDecoder {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        return d
    }
}
