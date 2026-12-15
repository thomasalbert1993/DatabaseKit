import CoreData
import Foundation
import Synchronization
import Testing
@testable import DatabaseKitCoreData
import DatabaseKitCoreDataTestSupport

/// `observeWillSave(_:)` on Core Data: the contexts' saves reported with what they save, the
/// handler's changes saved with them.
@MainActor
struct WillSaveTests {

    @Test("A task's save is reported with its inserted, updated and deleted objects")
    func reportsTheChanges() async throws {
        let (database, _) = try makeDatabase()
        try await database.seedItems(["a", "b"])
        let recorder = SaveRecorder()
        database.observeWillSave { _, changes in recorder.record(changes) }

        try await database.enqueueBackgroundTaskAndSave { context in
            let created = try TestItem.create(id: "c", in: context)
            created.name = "c"
            created.createdAt = .now
            try TestItem.fetch(id: "a", in: context).name = "A"
            context.delete(try TestItem.fetch(id: "b", in: context))
        }

        #expect(recorder.saves == [SaveRecorder.Save(inserted: ["c"], updated: ["a"], deleted: ["b"])])
    }

    @Test("What the handler changes is saved with the rest, and not reported again")
    func handlerChangesAreSaved() async throws {
        let (database, _) = try makeDatabase()
        let recorder = SaveRecorder()
        database.observeWillSave { _, changes in
            recorder.record(changes)
            for case let item as TestItem in changes.inserted {
                item.note = "seen"
            }
        }

        try await database.seedItems(["a"])

        #expect(recorder.saves.count == 1)
        let note = try await database.enqueueBackgroundTask { context in
            try TestItem.fetch(id: "a", in: context).note
        }
        #expect(note == "seen")
    }

    @Test("An object changed only through a to-many relationship isn't updated")
    func toManyOnlyIsNoUpdate() async throws {
        let (database, _) = try makeDatabase()
        try await database.seedItems(["a"], folderNamed: "Inbox")
        let recorder = SaveRecorder()
        database.observeWillSave { _, changes in recorder.record(changes) }

        try await database.enqueueBackgroundTaskAndSave { context in
            let item = try TestItem.fetch(id: "a", in: context)
            item.folder = nil
        }

        #expect(recorder.saves == [SaveRecorder.Save(inserted: [], updated: ["a"], deleted: [])])
    }

    @Test("The saves of another database's contexts aren't reported")
    func otherDatabasesIgnored() async throws {
        let (database, _) = try makeDatabase(name: "Observed")
        let (other, _) = try makeDatabase(name: "Other")
        let recorder = SaveRecorder()
        database.observeWillSave { _, changes in recorder.record(changes) }

        try await other.seedItems(["a"])

        #expect(recorder.saves.isEmpty)
    }
}

/// The saves a handler was told about, by the identifiers of their items and folders.
final class SaveRecorder: Sendable {

    struct Save: Equatable {
        var inserted: Set<String>
        var updated: Set<String>
        var deleted: Set<String>
    }

    var saves: [Save] {
        storage.withLock { $0 }
    }

    func record(_ changes: ContextChanges) {
        func ids(_ objects: [any DatabaseObject]) -> Set<String> {
            Set(objects.compactMap { ($0 as? TestItem)?.id ?? ($0 as? TestFolder)?.id })
        }
        let save = Save(inserted: ids(changes.inserted), updated: ids(changes.updated), deleted: ids(changes.deleted))
        storage.withLock { $0.append(save) }
    }

    private let storage = Mutex<[Save]>([])
}
