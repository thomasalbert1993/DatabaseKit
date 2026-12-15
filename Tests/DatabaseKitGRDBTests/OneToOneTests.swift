import Foundation
import Testing
import DatabaseKitGRDB
import DatabaseKitGRDBTestSupport

/// A schema of one-to-one relationships: a chain of steps (both links on the same entity), a badge
/// worn by one person.
enum OneToOneSchema: GRDBSchema {
    static let entities: [DatabaseEntity.Type] = [ChainStep.self, BadgePerson.self, Badge.self]
}

@Entity(store: .grdb, attributePrefix: "a_", relationshipPrefix: "r_")
final class ChainStep: DatabaseEntity, IdentifiableDatabaseObject {
    typealias Schema = OneToOneSchema
    @Attribute var id: String
    @Relationship(inverseKey: "r_next", access: .readWrite) var previous: ChainStep?
    @Relationship(inverseKey: "r_previous", access: .readWrite) var next: ChainStep?
}

@Entity(store: .grdb, attributePrefix: "a_", relationshipPrefix: "r_")
final class BadgePerson: DatabaseEntity, IdentifiableDatabaseObject {
    typealias Schema = OneToOneSchema
    @Attribute var id: String
    @Relationship(inverseKey: "r_wearer", access: .readWrite) var badge: Badge?
}

@Entity(store: .grdb, attributePrefix: "a_", relationshipPrefix: "r_")
final class Badge: DatabaseEntity, IdentifiableDatabaseObject {
    typealias Schema = OneToOneSchema
    @Attribute var id: String
    @Relationship(inverseKey: "r_badge", access: .readWrite) var wearer: BadgePerson?
}

@Suite("One-to-one: a to-one declared with an inverse key keeps both sides in step")
struct OneToOneTests {

    let database: Database<OneToOneSchema>

    init() throws {
        database = .ephemeral(name: "OneToOneTests-\(UUID().uuidString)")
        try database.setup()
    }

    @Test("Setting one side sets the other, in the work and once saved")
    func inverseIsSet() throws {
        try database.performAndSave { context in
            let first = try ChainStep.create(id: "1", in: context)
            let second = try ChainStep.create(id: "2", in: context)
            first.next = second
            #expect(second.previous === first)
            let person = try BadgePerson.create(id: "p", in: context)
            let badge = try Badge.create(id: "b", in: context)
            badge.wearer = person
            #expect(person.badge === badge)
        }
        try database.perform { context in
            let step2 = try ChainStep.fetch(id: "2", in: context)
            #expect(step2.previous?.id == "1")
            let p = try BadgePerson.fetch(id: "p", in: context)
            #expect(p.badge?.id == "b")
        }
    }

    @Test("Relinking detaches the former target and the new target's former owner")
    func relinkingDetaches() throws {
        try database.performAndSave { context in
            let first = try ChainStep.create(id: "1", in: context)
            let second = try ChainStep.create(id: "2", in: context)
            let third = try ChainStep.create(id: "3", in: context)
            first.next = second
            third.next = second // the second's previous was the first
            #expect(first.next == nil)
            #expect(second.previous === third)
            third.next = nil
            #expect(second.previous == nil)
        }
        try database.perform { context in
            let step1 = try ChainStep.fetch(id: "1", in: context)
            #expect(step1.next == nil)
            let step2 = try ChainStep.fetch(id: "2", in: context)
            #expect(step2.previous == nil)
        }
    }

    @Test("Deleting one side nullifies the other")
    func deletionNullifies() throws {
        try database.performAndSave { context in
            let person = try BadgePerson.create(id: "p", in: context)
            person.badge = try Badge.create(id: "b", in: context)
        }
        try database.performAndSave { context in
            context.delete(try Badge.fetch(id: "b", in: context))
        }
        try database.perform { context in
            let p = try BadgePerson.fetch(id: "p", in: context)
            #expect(p.badge == nil)
        }
    }
}

@Suite("Deletion: the loaded objects naming a deleted one forget it")
struct LoadedReferencesTests {

    let database: Database<OneToOneSchema>

    init() throws {
        database = .ephemeral(name: "LoadedReferencesTests-\(UUID().uuidString)")
        try database.setup()
    }

    @Test("A loaded step whose previous one is deleted no longer names it, and saves when changed again")
    func loadedReferenceNullified() throws {
        try database.performAndSave { context in
            let first = try ChainStep.create(id: "1", in: context)
            let second = try ChainStep.create(id: "2", in: context)
            first.next = second
        }
        try database.performAndSave { context in
            let second = try ChainStep.fetch(id: "2", in: context)
            #expect(second.previous?.id == "1") // loaded, naming the first
            context.delete(try ChainStep.fetch(id: "1", in: context))
            second.next = try ChainStep.create(id: "3", in: context) // written again in the work
        }
        try database.perform { context in
            let second = try ChainStep.fetch(id: "2", in: context)
            #expect(second.previous == nil)
            #expect(second.next?.id == "3")
        }
    }
}

@Suite("Saving: a saved context has no changes, as Core Data's")
struct SavedChangesTests {

    @Test("A change is a change until the context is saved, a flush by a query isn't a save")
    func hasChangesAfterSave() throws {
        let database: Database<OneToOneSchema> = .ephemeral(name: "SavedChangesTests-\(UUID().uuidString)")
        try database.setup()
        try database.performAndSave { context in
            #expect(!context.hasChanges)
            _ = try ChainStep.create(id: "1", in: context)
            #expect(context.hasChanges)
            _ = try ChainStep.fetch(id: "1", in: context) // the query flushes the insert
            #expect(context.hasChanges)
            try context.saveIfNeeded()
            #expect(!context.hasChanges)
            _ = try ChainStep.create(id: "2", in: context)
            #expect(context.hasChanges)
            try context.save()
            #expect(!context.hasChanges)
        }
        let count = try database.perform { try ChainStep.count(in: $0) }
        #expect(count == 2)
    }
}
