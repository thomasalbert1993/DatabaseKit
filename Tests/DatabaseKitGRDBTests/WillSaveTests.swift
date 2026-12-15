import Foundation
import Synchronization
import Testing
import DatabaseKitGRDB
import DatabaseKitGRDBTestSupport

/// `observeWillSave(_:)` on GRDB, as Core Data's `NSManagedObjectContextWillSave`: a work's saves
/// and the view context's write transactions reported with what they save, the handler's changes
/// written with them.
@MainActor
struct WillSaveTests {

    let database = Database<TestSchema>.ephemeral(name: "WillSaveTests-\(UUID().uuidString)")
    let recorder = SaveRecorder()

    init() throws {
        try database.setup()
        try database.performAndSave { context throws in
            let folder = try TestFolder.create(id: "Inbox", in: context)
            folder.name = "Inbox"
            for name in ["a", "b"] {
                let item = try TestItem.create(id: name, in: context)
                item.name = name
                item.folder = folder
            }
        }
        let recorder = recorder
        database.observeWillSave { _, changes in recorder.record(changes) }
    }

    @Test("A work's save is reported with its inserted, updated and deleted objects")
    func reportsTheChanges() async throws {
        try await database.enqueueBackgroundTaskAndSave { context in
            let created = try TestItem.create(id: "c", in: context)
            created.name = "c"
            try TestItem.fetch(id: "a", in: context).name = "A"
            context.delete(try TestItem.fetch(id: "b", in: context))
        }

        #expect(recorder.saves == [SaveRecorder.Save(inserted: ["c"], updated: ["a"], deleted: ["b"])])
    }

    @Test("What a query's flush wrote is reported at the save; an object inserted then deleted isn't")
    func flushedWritesAreReported() async throws {
        try await database.enqueueBackgroundTaskAndSave { context in
            _ = try TestItem.create(id: "c", in: context)
            let transient = try TestItem.create(id: "d", in: context)
            try TestItem.fetch(id: "a", in: context).name = "A"
            _ = try TestItem.count(in: context) // flushes
            try TestItem.fetch(id: "c", in: context).name = "C"
            context.delete(transient)
            context.delete(try TestItem.fetch(id: "a", in: context))
        }

        #expect(recorder.saves == [SaveRecorder.Save(inserted: ["c"], updated: [], deleted: ["a"])])
    }

    @Test("Each explicit save of a work is reported with what changed since the last one")
    func explicitSaves() async throws {
        try await database.enqueueBackgroundTaskAndSave { context in
            try TestItem.fetch(id: "a", in: context).name = "A"
            try context.save()
            try TestItem.fetch(id: "b", in: context).name = "B"
        }

        #expect(recorder.saves == [
            SaveRecorder.Save(inserted: [], updated: ["a"], deleted: []),
            SaveRecorder.Save(inserted: [], updated: ["b"], deleted: []),
        ])
    }

    @Test("What the handler changes is written with the rest, and not reported again")
    func handlerChangesAreSaved() async throws {
        database.observeWillSave { _, changes in
            for case let item as TestItem in changes.inserted {
                item.note = "seen"
            }
        }

        try await database.enqueueBackgroundTaskAndSave { context in
            _ = try TestItem.create(id: "c", in: context)
        }

        #expect(recorder.saves.count == 1)
        let note = try await database.enqueueBackgroundTask { context in
            try TestItem.fetch(id: "c", in: context).note
        }
        #expect(note == "seen")
    }

    @Test("An object changed only through a to-many relationship isn't updated")
    func toManyOnlyIsNoUpdate() async throws {
        try await database.enqueueBackgroundTaskAndSave { context in
            try TestItem.fetch(id: "a", in: context).folder = nil
        }

        #expect(recorder.saves == [SaveRecorder.Save(inserted: [], updated: ["a"], deleted: [])])
    }

    @Test("The view context's save is reported, the handler's changes committed with it")
    func viewContextSave() async throws {
        database.observeWillSave { _, changes in
            for case let item as TestItem in changes.updated {
                item.note = "seen"
            }
        }
        let context = database.viewContext
        try TestItem.fetch(id: "a", in: context).name = "A"

        try context.save()

        #expect(recorder.saves == [SaveRecorder.Save(inserted: [], updated: ["a"], deleted: [])])
        #expect(!context.hasChanges)
        let note = try await database.enqueueBackgroundTask { context in
            try TestItem.fetch(id: "a", in: context).note
        }
        #expect(note == "seen")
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
