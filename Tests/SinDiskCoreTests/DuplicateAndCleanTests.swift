import XCTest
import Darwin
@testable import SinDiskCore

final class DuplicateFinderTests: XCTestCase {
    func testFindsExactDuplicatesOnly() throws {
        let t = try TempTree()
        let size = 300_000
        try t.file("photos/a.jpg", bytes: size, seed: 7)
        try t.file("backup/a copy.jpg", bytes: size, seed: 7)
        // Тот же размер, те же начало и конец, но другая середина — не дубликат.
        try t.file("other/c.jpg", bytes: size, seed: 7, tail: 0xEE)
        // Жёсткая ссылка — не дубликат (одни и те же данные).
        try FileManager.default.linkItem(atPath: t.root + "/photos/a.jpg", toPath: t.root + "/photos/link.jpg")
        // Маленькие одинаковые файлы (хэшируются целиком на первом этапе).
        try t.file("s1.txt", bytes: 5_000, seed: 3)
        try t.file("s2.txt", bytes: 5_000, seed: 3)
        // Ниже порога — игнорируется.
        try t.file("tiny1", bytes: 10)
        try t.file("tiny2", bytes: 10)

        let root = DiskScanner().scan(path: t.root)
        let finder = DuplicateFinder(home: "/nonexistent-home")
        finder.minSize = 1024
        let groups = finder.find(in: root)

        XCTAssertEqual(groups.count, 2)
        let big = try XCTUnwrap(groups.first { $0.size == Int64(size) })
        XCTAssertEqual(big.files.count, 2)
        XCTAssertFalse(big.files.contains { $0.path.hasSuffix("c.jpg") })
        XCTAssertEqual(big.wasted, Int64(size))
        XCTAssertEqual(big.kind, .image)
        XCTAssertEqual(groups.first?.id, big.id, "Группы отсортированы по лишнему объёму")
    }

    func testKeepRules() {
        let old = Date(timeIntervalSince1970: 1_000)
        let new = Date(timeIntervalSince1970: 2_000_000)
        let g = DuplicateGroup(id: "x", size: 10, files: [
            DuplicateFile(path: "/Users/u/Downloads/a.jpg", size: 10, modified: old, created: old),
            DuplicateFile(path: "/Users/u/Pictures/long/path/a.jpg", size: 10, modified: new, created: new),
            DuplicateFile(path: "/Users/u/a.jpg", size: 10, modified: new, created: new),
        ])
        XCTAssertEqual(KeepRule.oldest.keeper(in: g, home: "/Users/u").path, "/Users/u/Downloads/a.jpg")
        XCTAssertEqual(KeepRule.shortestPath.keeper(in: g, home: "/Users/u").path, "/Users/u/a.jpg")
        XCTAssertNotEqual(KeepRule.notInDownloads.keeper(in: g, home: "/Users/u").path, "/Users/u/Downloads/a.jpg")
    }
}

final class CleanEngineTests: XCTestCase {
    func makeEngine(_ t: TempTree) throws -> CleanEngine {
        let store = SessionStore(directory: URL(fileURLWithPath: try t.dir(".sessions")))
        return CleanEngine(safety: SafetyGuard(home: "/nonexistent-home", ownBundlePath: nil), store: store)
    }

    func testTrashAndUndo() throws {
        let t = try TempTree()
        let path = try t.file("junk/file.log", bytes: 4_000)
        let engine = try makeEngine(t)

        let session = engine.clean([CleanRequest(path: path, size: 4_000)], title: "test")
        XCTAssertEqual(session.records.first?.status, .done, session.records.first?.message ?? "")
        XCTAssertFalse(FileManager.default.fileExists(atPath: path))
        XCTAssertTrue(session.canUndo)
        XCTAssertEqual(session.freed, 0)
        XCTAssertEqual(engine.store?.load().first?.id, session.id, "Сессия сохранена в журнал")

        let undone = engine.undo(session)
        XCTAssertEqual(undone.records.first?.status, .restored)
        XCTAssertTrue(FileManager.default.fileExists(atPath: path))
        XCTAssertFalse(undone.canUndo)
    }

    func testProtectedAndChangedFilesAreNotDeleted() throws {
        let t = try TempTree()
        let path = try t.file("doc.txt", bytes: 100)
        let engine = try makeEngine(t)
        let session = engine.clean([
            CleanRequest(path: "/System/Library/CoreServices/SystemVersion.plist", size: 1),
            CleanRequest(path: path, size: 100, expectedModified: Date(timeIntervalSince1970: 0)),
            CleanRequest(path: t.root + "/missing.txt", size: 1),
        ], title: "safety")
        XCTAssertEqual(session.records.map(\.status), [.failed, .skipped, .skipped])
        XCTAssertTrue(FileManager.default.fileExists(atPath: path))
        XCTAssertEqual(session.freed, 0)
    }

    func testPermanentDelete() throws {
        let t = try TempTree()
        let path = try t.file("cache/blob", bytes: 1_000)
        let engine = try makeEngine(t)
        let session = engine.clean([CleanRequest(path: path, size: 1_000, mode: .permanent)], title: "perm")
        XCTAssertEqual(session.records.first?.status, .done)
        XCTAssertEqual(session.freed, 1_000)
        XCTAssertFalse(FileManager.default.fileExists(atPath: path))
        XCTAssertFalse(session.canUndo)
    }

    func testDirectoryWithProtectedLibraryIsKept() throws {
        let t = try TempTree()
        let file = try t.file("archive/nested/Photos.PHOTOSLIBRARY/photo.jpg", bytes: 100)
        let folder = t.root + "/archive"
        let engine = try makeEngine(t)

        for mode in [CleanMode.trash, .permanent] {
            let session = engine.clean([CleanRequest(path: folder, size: 100, mode: mode)], title: "protected")
            XCTAssertEqual(session.records.first?.status, .failed)
            XCTAssertTrue(FileManager.default.fileExists(atPath: file))
        }
    }

    func testFileReplacedAtScannedPathIsKept() throws {
        let t = try TempTree()
        let path = try t.file("original.bin", bytes: 100)
        let tree = DiskScanner().scan(path: t.root)
        let identity = try XCTUnwrap(tree.child(named: "original.bin")?.identity)
        try FileManager.default.moveItem(atPath: path, toPath: t.root + "/moved.bin")
        try t.file("original.bin", bytes: 100, seed: 2)

        let engine = try makeEngine(t)
        let session = engine.clean([CleanRequest(path: path, size: 100, expectedIdentity: identity)], title: "replaced")
        XCTAssertEqual(session.records.first?.status, .skipped)
        XCTAssertTrue(FileManager.default.fileExists(atPath: path))
    }

    func testPermanentCleanupRejectsChangesBelowScannedDirectory() throws {
        let t = try TempTree()
        let old = try t.file(".Trash/folder/sub/old.bin", bytes: 4_096)
        let analyzer = Analyzer(home: t.root)
        let scan = DiskScanner().scan(path: t.root)
        let category = try XCTUnwrap(analyzer.analyze(tree: scan).first { $0.category == .trash })
        let item = try XCTUnwrap(category.items.first)
        let request = CleanRequest(path: item.path, size: item.size, mode: .permanent,
                                   expectedIdentity: try XCTUnwrap(item.identity),
                                   expectedContents: try XCTUnwrap(item.contents))
        let new = try t.file(".Trash/folder/sub/new.bin", bytes: 4_096)
        let engine = try makeEngine(t)

        XCTAssertEqual(engine.clean([request], title: "stale").records.first?.status, .failed)
        XCTAssertTrue(FileManager.default.fileExists(atPath: old))
        XCTAssertTrue(FileManager.default.fileExists(atPath: new))

        let fresh = DiskScanner().scan(path: t.root)
        let freshCategory = try XCTUnwrap(analyzer.analyze(tree: fresh).first { $0.category == .trash })
        let freshItem = try XCTUnwrap(freshCategory.items.first)
        let confirmed = CleanRequest(path: freshItem.path, size: freshItem.size, mode: .permanent,
                                     expectedIdentity: try XCTUnwrap(freshItem.identity),
                                     expectedContents: try XCTUnwrap(freshItem.contents))
        XCTAssertEqual(engine.clean([confirmed], title: "confirmed").records.first?.status, .done)
        XCTAssertFalse(FileManager.default.fileExists(atPath: freshItem.path))
    }

    func testJournalMustBeWritableBeforeCleanup() throws {
        let t = try TempTree()
        let path = try t.file("original.bin", bytes: 128)
        let invalid = try t.file("journal.bin", bytes: 128)
        let engine = CleanEngine(store: SessionStore(directory: URL(fileURLWithPath: invalid)))

        let session = engine.clean([CleanRequest(path: path, size: 128, mode: .permanent)], title: "unavailable")

        XCTAssertNotNil(session.journalError)
        XCTAssertEqual(session.records.first?.status, .skipped)
        XCTAssertTrue(FileManager.default.fileExists(atPath: path))
    }

    func testCleanupKeepsJournalAndItsParent() throws {
        let t = try TempTree()
        let journal = try t.dir("state/Sessions")
        let store = SessionStore(directory: URL(fileURLWithPath: journal))
        let engine = CleanEngine(store: store)
        let marker = try t.file("state/Sessions/marker", bytes: 128)
        let outside = try t.file("unrelated", bytes: 128)
        let paths = [t.root + "/state", journal, marker, outside]
        let requests = paths.map { CleanRequest(path: $0, size: 128, mode: .permanent) }

        let session = engine.clean(requests, title: "journal")
        XCTAssertEqual(session.records.map(\.status), [.failed, .failed, .failed, .done])
        XCTAssertTrue(FileManager.default.fileExists(atPath: marker))
        XCTAssertFalse(FileManager.default.fileExists(atPath: outside))
        XCTAssertEqual(store.load().first?.id, session.id)
    }

    func testTrashRejectsFolderWithNewNestedFile() throws {
        let t = try TempTree()
        let path = try t.dir("folder/deep")
        let tree = DiskScanner().scan(path: t.root)
        let folder = try XCTUnwrap(tree.child(named: "folder"))
        let original = try XCTUnwrap(folder.identity)
        let contents = try XCTUnwrap(folder.directorySnapshot())
        let new = try t.file("folder/deep/new.bin", bytes: 128)
        XCTAssertEqual(FileIdentity.read(at: folder.path), original)

        let engine = try makeEngine(t)
        let result = engine.clean([CleanRequest(path: folder.path, size: 128, expectedIdentity: original,
                                                expectedContents: contents)], title: "modified folder")
        XCTAssertEqual(result.records.first?.status, .failed)
        XCTAssertTrue(FileManager.default.fileExists(atPath: path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: new))
    }

    func testJournalContainsCompletedItemsBeforeBatchEnds() throws {
        let t = try TempTree()
        let first = try t.file("first.bin", bytes: 128)
        let second = try t.file("second.bin", bytes: 128)
        let engine = try makeEngine(t)
        let store = try XCTUnwrap(engine.store)
        let requests = [first, second].map { CleanRequest(path: $0, size: 128, mode: .permanent) }

        let session = engine.clean(requests, title: "checkpoints") { done, _ in
            if done == 1 {
                XCTAssertEqual(store.load().first?.records.map(\.originalPath), [first])
                XCTAssertEqual(store.load().first?.records.first?.status, .done)
                XCTAssertTrue(FileManager.default.fileExists(atPath: second))
            }
        }
        XCTAssertEqual(store.load().first?.records, session.records)
    }

    func testInterruptedTrashMoveCanBeRecoveredFromPendingRecord() throws {
        let t = try TempTree()
        let path = try t.file("original.bin", bytes: 128)
        let trash = try t.dir(".Trashes/\(getuid())") + "/renamed.bin"
        let store = try XCTUnwrap(makeEngine(t).store)
        let session = CleanSession(title: "interrupted", records: [])
        var pending = CleanRecord(originalPath: path, size: 128, mode: .trash, status: .failed)
        pending.normalizedOriginalPath = path
        pending.pendingVolumePath = t.root
        pending.pendingIdentity = try XCTUnwrap(FileIdentity.read(at: path))
        try store.begin(session)
        try store.checkpoint(pending, at: 0, in: session.id)
        try FileManager.default.moveItem(atPath: path, toPath: trash)

        let recovered = try XCTUnwrap(store.load().first)
        XCTAssertEqual(recovered.records.first?.trashedPath, trash)
        XCTAssertTrue(recovered.canUndo)
        XCTAssertEqual(CleanEngine(store: store).undo(recovered).records.first?.status, .restored)
        XCTAssertTrue(FileManager.default.fileExists(atPath: path))
    }

    func testPendingRecoverySurvivesSavingOtherRestoredFiles() throws {
        let t = try TempTree()
        let original = try t.file("original.bin", bytes: 128)
        let staged = t.root + "/offline.bin"
        let volume = t.root + "/volume"
        let ready = try t.file("available.bin", bytes: 128)
        let readyOriginal = t.root + "/restored.bin"
        let store = try XCTUnwrap(makeEngine(t).store)
        let session = CleanSession(title: "offline volume", records: [])

        var pending = CleanRecord(originalPath: original, size: 128, mode: .trash, status: .failed)
        pending.normalizedOriginalPath = original
        pending.pendingVolumePath = volume
        pending.pendingIdentity = try XCTUnwrap(FileIdentity.read(at: original))
        var completed = CleanRecord(originalPath: readyOriginal, trashedPath: ready, size: 128, mode: .trash, status: .done)
        completed.trashedIdentity = try XCTUnwrap(FileIdentity.read(at: ready))
        try store.begin(session)
        try store.checkpoint(pending, at: 0, in: session.id)
        try store.checkpoint(completed, at: 1, in: session.id)
        try FileManager.default.moveItem(atPath: original, toPath: staged)

        let engine = CleanEngine(store: store)
        let unavailable = try XCTUnwrap(store.load().first)
        let partial = engine.undo(unavailable)
        XCTAssertEqual(partial.records.map(\.status), [.failed, .restored])
        XCTAssertTrue(partial.canUndo)
        XCTAssertEqual(store.load().first?.records.first?.pendingIdentity, pending.pendingIdentity)

        let trash = try t.dir("volume/.Trashes/\(getuid())") + "/renamed.bin"
        try FileManager.default.moveItem(atPath: staged, toPath: trash)
        let restored = engine.undo(partial)
        XCTAssertEqual(restored.records.map(\.status), [.restored, .restored])
        XCTAssertTrue(FileManager.default.fileExists(atPath: original))
    }

    func testLegacyRecordCannotRestoreUnverifiedTrashPath() throws {
        let t = try TempTree()
        let trash = try t.file("trash/reused.bin", bytes: 128)
        let path = t.root + "/original.bin"
        let record = CleanRecord(originalPath: path, trashedPath: trash, size: 128, mode: .trash, status: .done)
        let engine = try makeEngine(t)
        let store = try XCTUnwrap(engine.store)
        XCTAssertTrue(store.save(CleanSession(title: "legacy", records: [record])))

        let session = try XCTUnwrap(store.load().first)
        XCTAssertTrue(session.records.first?.hasUnverifiedTrash == true)
        XCTAssertFalse(session.canUndo)
        _ = engine.undo(session)
        XCTAssertFalse(FileManager.default.fileExists(atPath: path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: trash))
    }

    func testPartialUndoCanBeRetried() throws {
        let t = try TempTree()
        let first = try t.file("first.bin", bytes: 100)
        let second = try t.file("second.bin", bytes: 100)
        let engine = try makeEngine(t)
        let session = engine.clean(
            [CleanRequest(path: first, size: 100), CleanRequest(path: second, size: 100)], title: "partial")
        XCTAssertEqual(session.doneCount, 2)

        try t.file("first.bin", bytes: 100, seed: 2)
        let partial = engine.undo(session)
        XCTAssertTrue(partial.canUndo)
        XCTAssertFalse(partial.undone)
        XCTAssertEqual(partial.records.map(\.status), [.done, .restored])

        try FileManager.default.removeItem(atPath: first)
        let restored = engine.undo(partial)
        XCTAssertEqual(restored.records.map(\.status), [.restored, .restored])
        XCTAssertFalse(restored.canUndo)
    }

    func testReplaceWithCloneKeepsPathAndContent() throws {
        let t = try TempTree()
        let keeper = try t.file("a/orig.bin", bytes: 200_000, seed: 9)
        let dup = try t.file("b/copy.bin", bytes: 200_000, seed: 9)
        let engine = try makeEngine(t)

        let session = engine.clean([CleanRequest(path: dup, size: 200_000, mode: .cloneOf(keeper))], title: "clone")
        let record = try XCTUnwrap(session.records.first)
        XCTAssertEqual(record.status, .done, record.message ?? "")
        XCTAssertTrue(FileManager.default.contentsEqual(atPath: keeper, andPath: dup))
        XCTAssertNotNil(record.trashedPath)

        let undone = engine.undo(session)
        XCTAssertEqual(undone.records.first?.status, .restored)
        XCTAssertTrue(FileManager.default.contentsEqual(atPath: keeper, andPath: dup))
        if let displaced = record.trashedPath { try? FileManager.default.removeItem(atPath: displaced) }
    }

    func testUndoCloneKeepsEditedFileAndOriginal() throws {
        let t = try TempTree()
        let keeper = try t.file("a/orig.bin", bytes: 200_000, seed: 9)
        let dup = try t.file("b/copy.bin", bytes: 200_000, seed: 9)
        let engine = try makeEngine(t)
        let session = engine.clean([CleanRequest(path: dup, size: 200_000, mode: .cloneOf(keeper))], title: "clone")
        let trashed = try XCTUnwrap(session.records.first?.trashedPath)
        let edited = Data([4, 5, 6])
        try edited.write(to: URL(fileURLWithPath: dup))

        let partial = engine.undo(session)
        XCTAssertTrue(partial.canUndo)
        XCTAssertEqual(try Data(contentsOf: URL(fileURLWithPath: dup)), edited)
        XCTAssertTrue(FileManager.default.contentsEqual(atPath: keeper, andPath: trashed))

        try FileManager.default.moveItem(atPath: dup, toPath: t.root + "/edited.bin")
        XCTAssertEqual(engine.undo(partial).records.first?.status, .restored)
        XCTAssertTrue(FileManager.default.contentsEqual(atPath: keeper, andPath: dup))
    }
}
