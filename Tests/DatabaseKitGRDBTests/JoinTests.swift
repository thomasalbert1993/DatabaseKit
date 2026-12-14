import Foundation
import Testing
import DatabaseKitGRDB
import DatabaseKitGRDBTestSupport

/// A schema with many-to-many relationships declared on one side only: the join table named
/// after the entity and the property (`join: .derived`), the other side reflecting it by
/// `inverseKey:`; a reflexive one with the default `ownerId`/`targetId` keys.
enum JoinSchema: GRDBSchema {
    static let entities: [DatabaseEntity.Type] = [JoinArticle.self, JoinTopic.self]
}

/// An article, tagged with topics, related to other articles.
@Entity(store: .grdb, attributePrefix: "a_", relationshipPrefix: "r_")
final class JoinArticle: DatabaseEntity, IdentifiableDatabaseObject {

    typealias Schema = JoinSchema

    @Attribute var id: String

    /// The title.
    @Attribute(access: .readWrite) var title: String

    /// The topics, through `JoinArticle_topics(joinArticleId, joinTopicId)`.
    @Relationship(join: .derived, access: .readWrite) var topics: [JoinTopic]

    /// The related articles, through `JoinArticle_related(ownerId, targetId)`.
    @Relationship(join: .derived, access: .readWrite) var related: [JoinArticle]

    /// The articles relating to this one: the same table, read the other way.
    @Relationship(inverseKey: "r_related") var relatedBy: [JoinArticle]
}

/// A topic, its articles read through the join table the articles declare.
@Entity(store: .grdb, attributePrefix: "a_", relationshipPrefix: "r_")
final class JoinTopic: DatabaseEntity, IdentifiableDatabaseObject {

    typealias Schema = JoinSchema

    @Attribute var id: String

    /// The name.
    @Attribute(access: .readWrite) var name: String

    /// The articles tagged with the topic: the inverse of `JoinArticle.topics`.
    @Relationship(inverseKey: "r_topics", access: .readWrite) var articles: [JoinArticle]
}

@Suite("Join tables: derived names, one declaration per relationship")
struct JoinTests {

    let database: Database<JoinSchema>

    init() throws {
        database = .ephemeral(name: "JoinTests-\(UUID().uuidString)")
        try database.setup()
    }

    @Test("The join table is named after the entity and the property, its keys after the tables")
    func derivedTable() throws {
        let joins = EntityRegistry.registry(for: JoinSchema.self).joinTables
        let topics = try #require(joins.first { $0.name == "JoinArticle_topics" })
        #expect(topics.ownerKey == "joinArticleId")
        #expect(topics.targetKey == "joinTopicId")
        let related = try #require(joins.first { $0.name == "JoinArticle_related" })
        #expect(related.ownerKey == "ownerId")
        #expect(related.targetKey == "targetId")
        #expect(joins.count == 2) // the inverses declare no table
    }

    @Test("The inverse of a many-to-many reads the join table the other way, and writes it")
    func inverseOfJoin() throws {
        try database.performAndSave { context in
            let swift = try JoinTopic.create(id: "swift", in: context)
            let sql = try JoinTopic.create(id: "sql", in: context)
            let first = try JoinArticle.create(id: "a1", in: context)
            first.topics = [swift, sql]
            let second = try JoinArticle.create(id: "a2", in: context)
            second.topics = [swift]
        }
        try database.perform { context in
            let swift = try JoinTopic.fetch(id: "swift", in: context)
            #expect(Set(swift.articles.map(\.id)) == ["a1", "a2"])
            let sql = try JoinTopic.fetch(id: "sql", in: context)
            #expect(sql.articles.map(\.id) == ["a1"])
            #expect(JoinTopic.fetchOrEmpty(matching: .articles(.any(.id("a2"))), in: context).map(\.id) == ["swift"])
        }
        try database.performAndSave { context in
            let sql = try JoinTopic.fetch(id: "sql", in: context)
            let second = try JoinArticle.fetch(id: "a2", in: context)
            sql.articles = [second] // written through the inverse: the join table replaced
        }
        try database.perform { context in
            let first = try JoinArticle.fetch(id: "a1", in: context)
            #expect(first.topics.map(\.id) == ["swift"])
            let second = try JoinArticle.fetch(id: "a2", in: context)
            #expect(Set(second.topics.map(\.id)) == ["swift", "sql"])
        }
    }

    @Test("A reflexive many-to-many is read from both sides")
    func reflexive() throws {
        try database.performAndSave { context in
            let first = try JoinArticle.create(id: "a1", in: context)
            let second = try JoinArticle.create(id: "a2", in: context)
            first.related = [second]
        }
        try database.perform { context in
            let second = try JoinArticle.fetch(id: "a2", in: context)
            #expect(second.relatedBy.map(\.id) == ["a1"])
            #expect(second.related.isEmpty)
        }
    }
}

/// A schema whose inverse names nothing: refused when set up.
enum BrokenInverseSchema: GRDBSchema {
    static let entities: [DatabaseEntity.Type] = [BrokenOwner.self, BrokenTarget.self]
}

@Entity(store: .grdb, attributePrefix: "a_", relationshipPrefix: "r_")
final class BrokenOwner: DatabaseEntity, IdentifiableDatabaseObject {
    typealias Schema = BrokenInverseSchema
    @Attribute var id: String
    /// An inverse that names no column of the targets.
    @Relationship(inverseKey: "r_misspelled") var targets: [BrokenTarget]
}

@Entity(store: .grdb, attributePrefix: "a_", relationshipPrefix: "r_")
final class BrokenTarget: DatabaseEntity, IdentifiableDatabaseObject {
    typealias Schema = BrokenInverseSchema
    @Attribute var id: String
    @Relationship(access: .readWrite) var owner: BrokenOwner?
}

@Suite("Inverse keys are checked when the database is set up")
struct InverseValidationTests {

    @Test("An inverse naming neither a column nor a join of the targets fails the setup")
    func unknownInverseKey() {
        let database = Database<BrokenInverseSchema>.ephemeral(name: "InverseValidationTests-\(UUID().uuidString)")
        #expect(throws: DatabaseError.unknownInverseKey(entity: "BrokenOwner", relationship: "targets", key: "r_misspelled")) {
            try database.setup()
        }
    }
}
