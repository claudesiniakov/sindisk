import Foundation

/// Последняя линия защиты: каждый путь проверяется здесь перед удалением.
public struct SafetyGuard: Sendable {
    public enum Verdict: Equatable, Sendable {
        case allowed
        case protected(String)

        public var isAllowed: Bool { self == .allowed }

        public var reason: String? {
            if case let .protected(r) = self { return r }
            return nil
        }
    }

    public let home: String
    public let ownBundlePath: String?

    public init(home: String = NSHomeDirectory(), ownBundlePath: String? = SafetyGuard.currentBundlePath) {
        self.home = SafetyGuard.normalize(home)
        self.ownBundlePath = ownBundlePath
    }

    public static var currentBundlePath: String? {
        let p = Bundle.main.bundlePath
        return p.hasSuffix(".app") ? p : nil
    }

    static let systemPrefixes = [
        "/System", "/usr", "/bin", "/sbin", "/private/var/db", "/var/db", "/Library/Apple",
        "/private/etc", "/etc", "/private/var/vm", "/var/vm",
    ]
    static let systemExceptions = ["/usr/local"]

    var exactProtected: Set<String> {
        var s: Set<String> = [
            "/", "/Users", "/Applications", "/Library", "/private", "/private/var", "/private/tmp",
            "/tmp", "/var", "/opt", "/usr/local", "/Applications/Utilities",
        ]
        let homeRoots = [
            "", "/Documents", "/Desktop", "/Downloads", "/Pictures", "/Movies", "/Music", "/Public",
            "/Applications", "/Library", "/Library/Caches", "/Library/Logs", "/Library/Application Support",
            "/Library/Developer", "/Library/Containers", "/Library/Group Containers", "/.Trash",
            "/Library/Mobile Documents", "/Library/Preferences", "/Library/LaunchAgents",
            "/Library/Saved Application State", "/Library/HTTPStorages", "/Library/WebKit",
            "/Library/Application Scripts",
        ]
        for r in homeRoots { s.insert(home + r) }
        return s
    }

    var personalSubtrees: [String] {
        [
            "/Library/Keychains", "/Library/Messages", "/Library/Mail", "/Library/Accounts",
            "/Library/Group Containers/group.com.apple.notes",
            "/Library/Cookies", "/Library/Safari",
        ].map { home + $0 } + ["/Library/Keychains"]
    }

    public func check(_ rawPath: String) -> Verdict {
        guard rawPath.hasPrefix("/") else { return .protected("Некорректный путь") }
        return checker()(Self.normalize(rawPath))
    }

    func checkTree(_ rawPath: String, isDirectory: Bool, expectedContents: [String: FileIdentity]? = nil) -> Verdict {
        guard rawPath.hasPrefix("/") else { return .protected("Некорректный путь") }
        let path = Self.normalize(rawPath)
        let check = checker()
        let verdict = check(path)
        guard verdict.isAllowed, isDirectory else { return verdict }

        var unreadable = false
        let root = URL(fileURLWithPath: path, isDirectory: true)
        let entries = FileManager.default.enumerator(at: root, includingPropertiesForKeys: []) { _, _ in
            unreadable = true
            return false
        }
        guard let entries else { return .protected("Не удалось проверить содержимое папки") }
        let changed = Verdict.protected("Содержимое папки изменилось после анализа")
        let prefix = path.hasSuffix("/") ? path : path + "/"
        var count = 0
        // Перечислитель FileManager не заходит в символические ссылки.
        for case let entry as URL in entries {
            let child = check(entry.path)
            if let reason = child.reason {
                return .protected("Папка содержит «\(entry.lastPathComponent)»: \(reason)")
            }
            if let expectedContents {
                guard entry.path.hasPrefix(prefix),
                      let expected = expectedContents[String(entry.path.dropFirst(prefix.count))],
                      FileIdentity.read(at: entry.path) == expected else { return changed }
                count += 1
            }
        }
        if unreadable { return .protected("Не удалось проверить содержимое папки") }
        if let expectedContents, count != expectedContents.count { return changed }
        return .allowed
    }

    private func checker() -> (String) -> Verdict {
        func fold(_ path: String) -> String { path.precomposedStringWithCanonicalMapping.lowercased() }
        let roots = Set(exactProtected.map(fold))
        let system = Self.systemPrefixes.map { ($0, fold($0)) }
        let personal = personalSubtrees.map(fold)
        let own = ownBundlePath.map { fold(Self.normalize($0)) }
        return { normalized in
            let path = fold(normalized)
            if roots.contains(path) {
                return .protected("Корневая папка «\((normalized as NSString).lastPathComponent)» не удаляется целиком")
            }
            for (prefix, folded) in system where Self.isInside(path, folded) {
                if Self.systemExceptions.contains(where: { Self.isInside(path, $0) }) { break }
                return .protected("Системная область \(prefix)")
            }
            if personal.contains(where: { Self.isInside(path, $0) }) {
                return .protected("Защищённые личные данные")
            }
            if path.split(separator: "/").contains(where: { $0.hasSuffix(".photoslibrary") }) {
                return .protected("Медиатека «Фото» — удаление только через приложение «Фото»")
            }
            if let own, Self.isInside(path, own) {
                return .protected("Файлы самого SinDisk")
            }
            return .allowed
        }
    }

    public static func isInside(_ path: String, _ prefix: String) -> Bool {
        path == prefix || path.hasPrefix(prefix.hasSuffix("/") ? prefix : prefix + "/")
    }

    /// Нормализует путь: убирает `.`/`..`, раскрывает символические ссылки в родительских каталогах
    /// (сам элемент не раскрывается — удаляется ссылка, а не её цель).
    public static func normalize(_ raw: String) -> String {
        let url = URL(fileURLWithPath: raw).standardizedFileURL
        var path = url.path
        if path == "/" || path.isEmpty { return "/" }
        if path.hasSuffix("/") { path.removeLast() }
        let parent = (path as NSString).deletingLastPathComponent
        let last = (path as NSString).lastPathComponent
        var resolvedParent = parent
        var buffer = [CChar](repeating: 0, count: Int(PATH_MAX))
        if realpath(parent, &buffer) != nil {
            resolvedParent = String(cString: buffer)
        }
        return resolvedParent == "/" ? "/" + last : resolvedParent + "/" + last
    }
}
