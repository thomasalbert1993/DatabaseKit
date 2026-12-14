import CoreData
import Foundation
import Testing
@testable import DatabaseKitCoreData
import DatabaseKitCoreDataTestSupport

@MainActor
struct BackgroundContextTests {

    @Test("a background context of the caller's own is tagged with its database, with the background merge policy")
    func taggedWithItsDatabase() throws {
        let (database, _) = try makeDatabase()

        let context = database.makeBackgroundContext()

        #expect(context.database === database)
        #expect(context.nsContext.concurrencyType == .privateQueueConcurrencyType)
        #expect(context.nsContext !== database.persistentContainer.viewContext)
        let mergePolicy = context.nsContext.performAndWait { context.nsContext.mergePolicy as AnyObject }
        let expected = database.configuration.backgroundMergePolicy.nsMergePolicy as AnyObject
        #expect(type(of: mergePolicy) == type(of: expected))
    }

    @Test("its saves reach the store, its objects referenced and resolved elsewhere")
    func savesAndReferences() async throws {
        let (database, _) = try makeDatabase()

        let context = database.makeBackgroundContext()
        let reference = try context.performAndWait {
            let item = TestItem(context: context.nsContext)
            item.id = "a"
            item.name = "a"
            item.createdAt = .now
            try context.nsContext.save()
            return DatabaseObjectReference(item)
        }

        #expect(try await database.itemCount() == 1)
        let resolved = try await database.enqueueBackgroundTask { context in
            try reference.resolve(in: context)?.id
        }
        #expect(resolved == "a")
    }
}
