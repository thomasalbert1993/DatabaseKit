import Foundation
import Testing
import DatabaseKitGRDB
import DatabaseKitGRDBTestSupport

/// A schema with a tree: an entity whose children are of its own type, their to-many declared by
/// the named column (`inverseKey:`), a key path into the class being a circular reference.
enum TreeSchema: GRDBSchema {
    static let entities: [DatabaseEntity.Type] = [TreeNode.self]
}

/// A node of a tree, its parent a node too.
@Entity(store: .grdb, attributePrefix: "a_", relationshipPrefix: "r_")
final class TreeNode: DatabaseEntity, IdentifiableDatabaseObject {

    typealias Schema = TreeSchema

    @Attribute var id: String

    /// The name.
    @Attribute(access: .readWrite) var name: String

    /// The parent, `nil` for a root.
    @Relationship(access: .readWrite) var parent: TreeNode?

    /// The children, by their `r_parent` column, named: the entity is its own target.
    @Relationship(inverseKey: "r_parent", access: .readWrite) var children: [TreeNode]
}

@Suite("Trees: a to-many by the named column of the targets' to-one")
struct TreeTests {

    let database: Database<TreeSchema>

    init() throws {
        database = .ephemeral(name: "TreeTests-\(UUID().uuidString)")
        try database.setup()
    }

    @Test("The children of a node are the nodes whose parent it is, read from both sides")
    func childrenByParent() throws {
        try database.performAndSave { context in
            let root = try TreeNode.create(id: "root", in: context)
            root.name = "root"
            for name in ["a", "b"] {
                let child = try TreeNode.create(id: name, in: context)
                child.name = name
                child.parent = root
            }
            let other = try TreeNode.create(id: "other", in: context)
            other.name = "other"
        }
        try database.perform { context in
            let root = try TreeNode.fetch(id: "root", in: context)
            #expect(Set(root.children.map(\.name)) == ["a", "b"])
            let a = try TreeNode.fetch(id: "a", in: context)
            #expect(a.parent?.id == "root")
            let other = try TreeNode.fetch(id: "other", in: context)
            #expect(other.children.isEmpty)
            #expect(TreeNode.fetchOrEmpty(matching: .children(.isEmpty), in: context).count == 3)
        }
    }

    @Test("Setting the children writes their parent")
    func settingChildren() throws {
        try database.performAndSave { context in
            let root = try TreeNode.create(id: "root", in: context)
            let leaf = try TreeNode.create(id: "leaf", in: context)
            root.children = [leaf]
        }
        try database.perform { context in
            let leaf = try TreeNode.fetch(id: "leaf", in: context)
            #expect(leaf.parent?.id == "root")
        }
    }
}
