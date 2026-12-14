import CoreData
import Foundation
import Testing
@testable import DatabaseKitCoreData
import DatabaseKitCoreDataTestSupport

/// A policy of its own, built on a predefined merge type.
private final class CustomMergePolicy: NSMergePolicy, @unchecked Sendable {
    static let shared = CustomMergePolicy(merge: .mergeByPropertyObjectTrumpMergePolicyType)
}

@MainActor
struct MergePolicyTests {

    @Test("the predefined policies are read back as themselves")
    func predefinedRoundTrip() throws {
        let (database, _) = try makeDatabase()
        let policies: [DatabaseConfiguration.MergePolicy] = [.error, .propertyStoreTrump, .propertyObjectTrump, .overwrite, .rollback]
        for policy in policies {
            database.viewContext.mergePolicy = policy
            #expect(database.viewContext.mergePolicy == policy)
        }
    }

    @Test("a custom policy is read back as custom, even when built on a predefined merge type")
    func customRoundTrip() throws {
        let (database, _) = try makeDatabase()
        database.viewContext.mergePolicy = .custom(CustomMergePolicy.shared)
        #expect(database.viewContext.mergePolicy == .custom(CustomMergePolicy.shared))
        #expect(database.viewContext.nsContext.mergePolicy as? NSMergePolicy === CustomMergePolicy.shared)
    }

    @Test("the configured custom policies are given to the view context and to the background contexts")
    func customFromConfiguration() async throws {
        let database = TestDatabase(configuration: DatabaseConfiguration(
            name: "CustomMergePolicy",
            storage: .ephemeral,
            viewContextMergePolicy: .custom(CustomMergePolicy.shared),
            backgroundMergePolicy: .custom(CustomMergePolicy.shared)
        ))
        try database.setup()
        #expect(database.viewContext.mergePolicy == .custom(CustomMergePolicy.shared))
        let backgroundPolicy = try database.perform { context in
            context.mergePolicy
        }
        #expect(backgroundPolicy == .custom(CustomMergePolicy.shared))
        let queuedPolicy = try await database.enqueueBackgroundTask(label: "custom") { context in
            context.mergePolicy
        }
        #expect(queuedPolicy == .custom(CustomMergePolicy.shared))
    }
}
