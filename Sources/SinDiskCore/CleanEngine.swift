import Foundation
import Darwin

public enum CleanMode: Codable, Hashable, Sendable {
    /// Переместить в Корзину (можно отменить).
    case trash
    /// Удалить без Корзины.
    case permanent
    /// Заменить файл APFS-клоном указанного файла: путь сохраняется, данные общие.
    case cloneOf(String)
}

public struct CleanRequest: Sendable, Hashable {
    public let path: String
    public let size: Int64
    public let mode: CleanMode
    /// Для файлов: дата изменения на момент анализа. Если файл изменился — он пропускается.
    public let expectedModified: Date?
    public let expectedIdentity: FileIdentity?
    public let expectedContents: [String: FileIdentity]?
    /// Для дубликатов: путь оставляемой копии. Перед удалением содержимое сверяется побайтно;
    /// если копии больше не совпадают (или оставляемой нет) — файл пропускается.
    public let mustMatch: String?

    public init(path: String, size: Int64, mode: CleanMode = .trash, expectedModified: Date? = nil,
                mustMatch: String? = nil, expectedIdentity: FileIdentity? = nil,
                expectedContents: [String: FileIdentity]? = nil) {
        self.path = path
        self.size = size
        self.mode = mode
        self.expectedModified = expectedModified
        self.expectedIdentity = expectedIdentity
        self.expectedContents = expectedContents
        if case let .cloneOf(keeper) = mode { self.mustMatch = mustMatch ?? keeper } else { self.mustMatch = mustMatch }
    }
}

public struct CleanRecord: Codable, Identifiable, Sendable, Hashable {
    public enum Status: String, Codable, Sendable { case done, skipped, failed, restored }

    public var id: UUID
    public let originalPath: String
    public var trashedPath: String?
    public let size: Int64
    public let mode: CleanMode
    public var status: Status
    public var message: String?
    var cloneIdentity: FileIdentity?
    var trashedIdentity: FileIdentity?
    var normalizedOriginalPath: String?
    var pendingIdentity: FileIdentity?
    var pendingVolumePath: String?
    public internal(set) var removedDescendants: [String]?

    public var canRestore: Bool { trashedPath != nil && trashedIdentity != nil && (status == .done || status == .failed) }
    public var canRetryRecovery: Bool { pendingIdentity != nil && mode != .permanent }
    public var hasUnverifiedTrash: Bool { trashedPath != nil && trashedIdentity == nil && status != .restored }

    public init(id: UUID = UUID(), originalPath: String, trashedPath: String? = nil, size: Int64,
                mode: CleanMode, status: Status, message: String? = nil) {
        self.id = id
        self.originalPath = originalPath
        self.trashedPath = trashedPath
        self.size = size
        self.mode = mode
        self.status = status
        self.message = message
    }
}

public struct CleanSession: Codable, Identifiable, Sendable, Hashable {
    public var id: UUID
    public let date: Date
    public let title: String
    public var records: [CleanRecord]
    public var undone: Bool
    public var journalError: String?

    public init(id: UUID = UUID(), date: Date = Date(), title: String, records: [CleanRecord], undone: Bool = false) {
        self.id = id
        self.date = date
        self.title = title
        self.records = records
        self.undone = undone
    }

    /// Оценка размера окончательно удалённых объектов.
    public var freed: Int64 {
        records.filter { $0.status == .done && $0.mode == .permanent }.reduce(0) { $0 + $1.size }
    }

    public var doneCount: Int { records.filter { $0.status == .done }.count }
    public var problems: [CleanRecord] { records.filter { $0.status == .failed || $0.status == .skipped } }

    public var canUndo: Bool {
        records.contains { $0.canRestore || $0.canRetryRecovery }
    }
}

/// Журнал сессий очистки (JSON-файлы, хранение 90 дней).
public final class SessionStore: @unchecked Sendable {
    public let directory: URL
    private let lock = NSLock()

    public init(directory: URL) {
        self.directory = directory
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    public static var defaultDirectory: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory() + "/Library/Application Support")
        return base.appendingPathComponent("SinDisk/Sessions", isDirectory: true)
    }

    private var encoder: JSONEncoder {
        let e = JSONEncoder()
        e.dateEncodingStrategy = .iso8601
        e.outputFormatting = [.prettyPrinted, .sortedKeys]
        return e
    }

    private var decoder: JSONDecoder {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        return d
    }

    @discardableResult
    public func save(_ session: CleanSession) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        do {
            try write(session, to: sessionURL(session.id))
        } catch {
            return false
        }
        try? FileManager.default.removeItem(at: checkpointDirectory(session.id))
        return true
    }

    func begin(_ session: CleanSession) throws {
        lock.lock()
        defer { lock.unlock() }
        try FileManager.default.createDirectory(at: checkpointDirectory(session.id), withIntermediateDirectories: true)
        try write(session, to: sessionURL(session.id))
    }

    func checkpoint(_ record: CleanRecord, at index: Int, in sessionID: UUID) throws {
        lock.lock()
        defer { lock.unlock() }
        let url = checkpointDirectory(sessionID).appendingPathComponent("\(index).json")
        try write(record, to: url)
    }

    private func write<T: Encodable>(_ value: T, to url: URL) throws {
        try encoder.encode(value).write(to: url, options: .atomic)
    }

    private func sessionURL(_ id: UUID) -> URL {
        directory.appendingPathComponent("\(id.uuidString).json")
    }

    private func checkpointDirectory(_ id: UUID) -> URL {
        directory.appendingPathComponent("\(id.uuidString).pending", isDirectory: true)
    }

    func overlaps(_ path: String) -> Bool {
        func fold(_ value: String) -> String {
            SafetyGuard.normalize(value).precomposedStringWithCanonicalMapping.lowercased()
        }
        let target = fold(path)
        return [directory.path, directory.resolvingSymlinksInPath().path].contains { journal in
            let location = fold(journal)
            return SafetyGuard.isInside(target, location) || SafetyGuard.isInside(location, target)
        }
    }

    public func load() -> [CleanSession] {
        lock.lock()
        defer { lock.unlock() }
        let files = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
        return files.filter { $0.pathExtension == "json" }
            .compactMap { loadSession(at: $0) }
            .sorted { $0.date > $1.date }
    }

    private func loadSession(at url: URL) -> CleanSession? {
        guard var session = try? decoder.decode(CleanSession.self, from: Data(contentsOf: url)) else { return nil }
        if session.records.isEmpty {
            let folder = checkpointDirectory(session.id)
            let entries = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
            session.records = entries.compactMap { url -> (Int, CleanRecord)? in
                guard url.pathExtension == "json",
                      let index = Int(url.deletingPathExtension().lastPathComponent),
                      let record = try? decoder.decode(CleanRecord.self, from: Data(contentsOf: url)) else { return nil }
                return (index, record)
            }.sorted { $0.0 < $1.0 }.map { $0.1 }
        }
        session.records = session.records.map(recoverPending)
        return session
    }

    func recoverPending(_ record: CleanRecord) -> CleanRecord {
        guard let identity = record.pendingIdentity else { return record }
        var recovered = record
        guard record.mode != .permanent, let original = record.normalizedOriginalPath else {
            recovered.pendingIdentity = nil
            recovered.pendingVolumePath = nil
            recovered.message = "Очистка прервалась. Проверьте исходное место."
            return recovered
        }
        if FileIdentity.read(at: original)?.isSameObject(as: identity) == true {
            recovered.pendingIdentity = nil
            recovered.pendingVolumePath = nil
            recovered.status = .skipped
            recovered.message = "Очистка прервалась. Объект находится на исходном месте."
            return recovered
        }

        var folders = Set([URL.trashDirectory])
        if let volume = record.pendingVolumePath {
            folders.insert(URL(fileURLWithPath: volume).appendingPathComponent(".Trashes/\(getuid())", isDirectory: true))
        }
        var matches: [String: FileIdentity] = [:]
        for folder in folders {
            let entries = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
            for entry in entries {
                if let current = FileIdentity.read(at: entry.path), current.isSameObject(as: identity) {
                    matches[SafetyGuard.normalize(entry.path)] = current
                }
            }
        }
        if matches.count == 1, let (path, current) = matches.first {
            recovered.trashedPath = path
            recovered.trashedIdentity = current
            recovered.pendingIdentity = nil
            recovered.pendingVolumePath = nil
            recovered.message = "Очистка прервалась. Оригинал найден в Корзине и доступен для восстановления."
        } else {
            recovered.message = "Оригинал пока не удалось подтвердить в Корзине. Подключите исходный диск и повторите восстановление."
        }
        return recovered
    }

    public func prune(olderThan days: Int = 90, now: Date = Date()) {
        let cutoff = now.addingTimeInterval(-Double(days) * 86_400)
        for s in load() where s.date < cutoff {
            try? FileManager.default.removeItem(at: sessionURL(s.id))
            try? FileManager.default.removeItem(at: checkpointDirectory(s.id))
        }
    }
}

/// Выполняет удаление: проверки SafetyGuard, перепроверка файла, Корзина, журнал, откат.
public final class CleanEngine: @unchecked Sendable {
    public let safety: SafetyGuard
    public let store: SessionStore?
    private let fm = FileManager.default

    public init(safety: SafetyGuard = SafetyGuard(), store: SessionStore? = nil) {
        self.safety = safety
        self.store = store
    }

    public func clean(
        _ requests: [CleanRequest],
        title: String,
        progress: ((Int, Int) -> Void)? = nil
    ) -> CleanSession {
        var session = CleanSession(title: title, records: [])
        guard !requests.isEmpty else { return session }
        var journalUnavailable = false
        do {
            try store?.begin(session)
        } catch {
            journalUnavailable = true
            session.journalError = "Не удалось открыть журнал очистки: \(error.localizedDescription)"
        }
        for (i, req) in requests.enumerated() {
            if journalUnavailable {
                session.records.append(CleanRecord(originalPath: req.path, size: req.size, mode: req.mode,
                                                   status: .skipped, message: "Журнал очистки недоступен"))
            } else {
                let id = session.id
                let record = perform(req) { pending in
                    do {
                        try self.store?.checkpoint(pending, at: i, in: id)
                    } catch {
                        journalUnavailable = true
                        throw error
                    }
                }
                session.records.append(record)
                do {
                    if !journalUnavailable { try store?.checkpoint(record, at: i, in: id) }
                } catch {
                    journalUnavailable = true
                }
                if journalUnavailable { session.journalError = "Не удалось сохранить запись. Оставшиеся объекты пропущены." }
            }
            progress?(i + 1, requests.count)
        }
        if let store, !store.save(session), session.journalError == nil {
            session.journalError = "Не удалось завершить запись журнала. Поэлементные записи сохранены."
        }
        return session
    }

    private func perform(_ req: CleanRequest, persistPending: (CleanRecord) throws -> Void) -> CleanRecord {
        var record = CleanRecord(
            id: UUID(), originalPath: req.path, trashedPath: nil, size: req.size,
            mode: req.mode, status: .failed, message: nil
        )
        let verdict = safety.check(req.path)
        guard verdict.isAllowed else {
            record.message = verdict.reason
            return record
        }
        let path = SafetyGuard.normalize(req.path)
        guard store?.overlaps(path) != true else {
            record.message = "Путь содержит журнал SinDisk или находится внутри него"
            return record
        }
        guard let identity = FileIdentity.read(at: path), let attrs = try? fm.attributesOfItem(atPath: path) else {
            record.status = .skipped
            record.message = "Объект исчез или недоступен для проверки"
            return record
        }
        let identityMatches = req.expectedIdentity.map { $0 == identity } ?? true
        let modificationMatches: Bool
        if let expected = req.expectedModified {
            let actual = attrs[.modificationDate] as? Date
            modificationMatches = actual.map { abs($0.timeIntervalSince(expected)) <= 1 } ?? false
        } else {
            modificationMatches = true
        }
        guard identityMatches, modificationMatches else {
            record.status = .skipped
            record.message = "Файл изменился после анализа"
            return record
        }

        let isDirectory = attrs[.type] as? FileAttributeType == .typeDirectory
        guard !isDirectory || req.expectedIdentity == nil || req.expectedContents != nil else {
            record.message = "Не удалось подтвердить содержимое папки"
            return record
        }

        if let keeper = req.mustMatch {
            guard SafetyGuard.normalize(keeper) != path, fm.fileExists(atPath: keeper) else {
                record.status = .skipped
                record.message = "Оставляемая копия не найдена — файл не тронут"
                return record
            }
            guard fm.contentsEqual(atPath: keeper, andPath: path) else {
                record.status = .skipped
                record.message = "Копии больше не совпадают — файл не тронут"
                return record
            }
        }

        guard FileIdentity.read(at: path) == identity else {
            record.status = .skipped
            record.message = "Файл изменился во время проверки"
            return record
        }
        record.normalizedOriginalPath = path
        do {
            var pending = record
            pending.pendingIdentity = identity
            if req.mode != .permanent {
                pending.pendingVolumePath = (try? URL(fileURLWithPath: path).resourceValues(forKeys: [.volumeURLKey]))?.volume?.path
            }
            try persistPending(pending)
            let verdictForTree = safety.checkTree(path, isDirectory: isDirectory, expectedContents: req.expectedContents)
            guard verdictForTree.isAllowed else {
                record.message = verdictForTree.reason
                return record
            }
            guard FileIdentity.read(at: path) == identity else {
                record.status = .skipped
                record.message = "Файл изменился во время проверки"
                return record
            }
            switch req.mode {
            case .trash:
                record.trashedPath = try moveToTrash(path)
            case .permanent:
                if let contents = req.expectedContents {
                    var removed: [String] = []
                    do {
                        try removeVerifiedTree(path, identity: identity, contents: contents, removed: &removed)
                    } catch {
                        record.removedDescendants = removed.map { (req.path as NSString).appendingPathComponent($0) }
                        throw error
                    }
                } else {
                    try fm.removeItem(atPath: path)
                }
            case let .cloneOf(keeper):
                try replaceWithClone(path, keeper: keeper, identity: identity, record: &record)
            }
            if let trashed = record.trashedPath { record.trashedIdentity = FileIdentity.read(at: trashed) }
            record.status = .done
        } catch {
            record.message = error.localizedDescription
        }
        return record
    }

    /// Удаляет только перечисленные при анализе элементы. Новые записи не удаляются рекурсивно.
    private func removeVerifiedTree(_ root: String, identity: FileIdentity, contents: [String: FileIdentity],
                                    removed: inout [String]) throws {
        var unlinked = Set<FileIdentity>()
        func remove(_ path: String, expected: FileIdentity) throws {
            var info = stat()
            guard lstat(path, &info) == 0 else {
                throw CleanError("Объект исчез или недоступен: \(path)")
            }
            let current = FileIdentity(info)
            let isDirectory = (info.st_mode & mode_t(S_IFMT)) == mode_t(S_IFDIR)
            let requiresSameRevision = !isDirectory && !unlinked.contains(expected)
            guard requiresSameRevision ? current == expected : current.isSameObject(as: expected) else {
                throw CleanError("Объект изменился во время очистки: \(path)")
            }
            let result = isDirectory ? rmdir(path) : unlink(path)
            guard result == 0 else {
                throw CleanError("Не удалось удалить «\(path)»: \(String(cString: strerror(errno)))")
            }
            if !isDirectory, info.st_nlink > 1 { unlinked.insert(expected) }
        }
        for (relative, expected) in contents.sorted(by: { $0.key.count > $1.key.count }) {
            try remove(root + "/" + relative, expected: expected)
            removed.append(relative)
        }
        try remove(root, expected: identity)
    }

    private func moveToTrash(_ path: String) throws -> String? {
        var resulting: NSURL?
        try fm.trashItem(at: URL(fileURLWithPath: path), resultingItemURL: &resulting)
        return resulting?.path
    }

    /// Клонирует `keeper` во временный файл, переносит метаданные дубликата, отправляет
    /// дубликат в Корзину и ставит клон на его место. Операцию можно отменить.
    private func replaceWithClone(_ path: String, keeper: String, identity: FileIdentity,
                                  record: inout CleanRecord) throws {
        let originalType = try fm.attributesOfItem(atPath: path)[.type] as? FileAttributeType
        let keeperType = try fm.attributesOfItem(atPath: keeper)[.type] as? FileAttributeType
        guard originalType == .typeRegular, keeperType == .typeRegular else {
            throw CleanError("Клонировать можно только обычные файлы")
        }
        let dir = (path as NSString).deletingLastPathComponent
        let tmp = dir + "/.sindisk-clone-\(UUID().uuidString)"
        guard clonefile(keeper, tmp, 0) == 0 else {
            let code = errno
            if code == EXDEV { throw CleanError("Копии на разных томах — клонирование невозможно") }
            throw CleanError("Не удалось создать клон: \(String(cString: strerror(code)))")
        }
        defer { unlink(tmp) }
        // ACL + POSIX-атрибуты (права, даты) + расширенные атрибуты (теги Finder).
        let metadataFlags: copyfile_flags_t = (1 << 0) | (1 << 1) | (1 << 2)
        guard copyfile(path, tmp, nil, metadataFlags) == 0 else {
            throw CleanError("Не удалось перенести метаданные файла: \(String(cString: strerror(errno)))")
        }
        guard fm.contentsEqual(atPath: path, andPath: tmp), FileIdentity.read(at: path) == identity else {
            throw CleanError("Файл изменился во время клонирования")
        }
        record.trashedPath = try moveToTrash(path)
        if let trashed = record.trashedPath { record.trashedIdentity = FileIdentity.read(at: trashed) }
        guard renamex_np(tmp, path, UInt32(RENAME_EXCL)) == 0 else {
            let message = String(cString: strerror(errno))
            if let trashed = record.trashedPath, (try? fm.moveItem(atPath: trashed, toPath: path)) != nil {
                record.trashedPath = nil
                record.trashedIdentity = nil
            }
            throw CleanError("Не удалось поставить клон на место: \(message)")
        }
        record.cloneIdentity = FileIdentity.read(at: path)
    }

    /// Возвращает файлы сессии из Корзины на исходные места.
    public func undo(_ session: CleanSession) -> CleanSession {
        guard session.canUndo else { return session }
        var updated = session
        updated.journalError = nil
        if let store { updated.records = updated.records.map(store.recoverPending) }
        for i in updated.records.indices.reversed() {
            let r = updated.records[i]
            guard r.canRestore, let trashed = r.trashedPath, let expected = r.trashedIdentity else { continue }
            let original = r.normalizedOriginalPath ?? r.originalPath
            if let normalized = r.normalizedOriginalPath, SafetyGuard.normalize(original) != normalized {
                updated.records[i].message = "Расположение исходной папки изменилось"
                continue
            }
            let trashIdentity = FileIdentity.read(at: trashed)
            guard trashIdentity == expected else {
                if FileIdentity.read(at: original).map({ $0.isSameObject(as: expected) }) == true {
                    updated.records[i].status = .restored
                    updated.records[i].message = nil
                } else {
                    updated.records[i].message = trashIdentity == nil ? "Файла уже нет в Корзине" : "Сохранённый оригинал изменился"
                }
                continue
            }
            do {
                if let current = FileIdentity.read(at: original) {
                    guard case .cloneOf = r.mode, current == r.cloneIdentity else {
                        updated.records[i].message = "Исходный путь уже занят или клон изменился"
                        continue
                    }
                    let verdict = safety.check(original)
                    guard verdict.isAllowed else { throw CleanError(verdict.reason ?? "Исходный путь защищён") }
                    // При ошибке оба файла остаются на своих местах. После обмена клон остаётся в Корзине.
                    guard renamex_np(original, trashed, UInt32(RENAME_SWAP)) == 0 else {
                        throw CleanError("Не удалось вернуть оригинал: \(String(cString: strerror(errno)))")
                    }
                } else {
                    let parent = (original as NSString).deletingLastPathComponent
                    try fm.createDirectory(atPath: parent, withIntermediateDirectories: true)
                    try fm.moveItem(atPath: trashed, toPath: original)
                }
                updated.records[i].status = .restored
                updated.records[i].message = nil
            } catch {
                updated.records[i].message = error.localizedDescription
            }
        }
        updated.undone = !updated.canUndo && !updated.records.contains(where: \.hasUnverifiedTrash)
            && updated.records.contains { $0.status == .restored }
        if let store, !store.save(updated) { updated.journalError = "Не удалось сохранить результат восстановления." }
        return updated
    }
}

public struct CleanError: LocalizedError, Sendable {
    public let message: String
    public init(_ message: String) { self.message = message }
    public var errorDescription: String? { message }
}
