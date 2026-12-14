import Foundation
import Testing
import DatabaseKitGRDB
import DatabaseKitGRDBTestSupport

/// A schema whose deletions cascade: a folder deletes its files and its cover, a file its tags'
/// join rows (nullify, the default) but not the tags.
enum CascadeSchema: GRDBSchema {
    static let entities: [DatabaseEntity.Type] = [CascadeFolder.self, CascadeFile.self, CascadeCover.self, CascadeTag.self]
}

@Entity(store: .grdb, attributePrefix: "a_", relationshipPrefix: "r_")
final class CascadeFolder: DatabaseEntity, IdentifiableDatabaseObject {
    typealias Schema = CascadeSchema
    @Attribute var id: String
    /// The files, deleted with the folder.
    @Relationship(inverseKey: "r_folder", deleteRule: .cascade) var files: [CascadeFile]
    /// The cover, deleted with the folder.
    @Relationship(deleteRule: .cascade, access: .readWrite) var cover: CascadeCover?
}

@Entity(store: .grdb, attributePrefix: "a_", relationshipPrefix: "r_")
final class CascadeFile: DatabaseEntity, IdentifiableDatabaseObject {
    typealias Schema = CascadeSchema
    @Attribute var id: String
    @Relationship(access: .readWrite) var folder: CascadeFolder?
    /// The tags, kept when the file goes.
    @Relationship(join: .derived, access: .readWrite) var tags: [CascadeTag]
}

@Entity(store: .grdb, attributePrefix: "a_", relationshipPrefix: "r_")
final class CascadeCover: DatabaseEntity, IdentifiableDatabaseObject {
    typealias Schema = CascadeSchema
    @Attribute var id: String
}

@Entity(store: .grdb, attributePrefix: "a_", relationshipPrefix: "r_")
final class CascadeTag: DatabaseEntity, IdentifiableDatabaseObject {
    typealias Schema = CascadeSchema
    @Attribute var id: String
    @Relationship(inverseKey: "r_tags") var files: [CascadeFile]
}

@Suite("Delete rules: the cascading relationships delete their targets")
struct CascadeTests {

    let database: Database<CascadeSchema>

    init() throws {
        database = .ephemeral(name: "CascadeTests-\(UUID().uuidString)")
        try database.setup()
    }

    @Test("Deleting a folder deletes its files and its cover, its files' tags are kept")
    func cascade() throws {
        try database.performAndSave { context in
            let folder = try CascadeFolder.create(id: "f", in: context)
            folder.cover = try CascadeCover.create(id: "c", in: context)
            let tag = try CascadeTag.create(id: "t", in: context)
            for id in ["a", "b"] {
                let file = try CascadeFile.create(id: id, in: context)
                file.folder = folder
                file.tags = [tag]
            }
            _ = try CascadeFile.create(id: "loose", in: context)
        }
        try database.performAndSave { context in
            let folder = try CascadeFolder.fetch(id: "f", in: context)
            context.delete(folder)
        }
        try database.perform { context in
            #expect(CascadeFolder.fetchOrEmpty(in: context).isEmpty)
            #expect(CascadeFile.fetchOrEmpty(in: context).map(\.id) == ["loose"])
            #expect(CascadeCover.fetchOrEmpty(in: context).isEmpty)
            let tag = try CascadeTag.fetch(id: "t", in: context)
            #expect(tag.files.isEmpty)
        }
    }
}
