import Foundation
import Testing
import DatabaseKit

/// A schema and an entity with no engine: the core's types stand on their own.
enum CoreTestSchema: DatabaseSchema { }

final class Note: DatabaseObject, IdentifiableDatabaseObject {
    typealias Schema = CoreTestSchema
    static var idKey: String { "a_id" }
    let id: String
    var isZombie: Bool { false }
    init(id: String) { self.id = id }

    struct Query: DatabaseQuery {
        let expression: QueryExpression<Note>
        init(_ expression: QueryExpression<Note>) { self.expression = expression }
        static func text(_ match: Match<String>) -> Query { .init(.match("a_text", match)) }
        static func kind(_ match: Match<Kind>) -> Query { .init(.match("a_kind", match)) }
        static func score(_ match: Match<Double?>) -> Query { .init(.match("a_score", match)) }
        static func tags(_ match: CollectionMatch<Tag>) -> Query { .init(.collection("r_tags", match)) }
        static func folder(_ query: Folder.Query) -> Query { .init(.relation("r_folder", Folder.self, query.expression)) }
    }
    struct Sort: DatabaseSort {
        let expression: SortExpression<Note>
        init(_ expression: SortExpression<Note>) { self.expression = expression }
        static var text: Sort { .init(key: "a_text") }
    }
    static var text: Field<Note, String> { .init(key: "a_text") }

    enum Kind: String { case note, marker }
}

final class Tag: DatabaseObject, IdentifiableDatabaseObject {
    typealias Schema = CoreTestSchema
    static var idKey: String { "a_id" }
    let id: String
    var isZombie: Bool { false }
    init(id: String) { self.id = id }
    struct Query: DatabaseQuery {
        let expression: QueryExpression<Tag>
        init(_ expression: QueryExpression<Tag>) { self.expression = expression }
        static func name(_ match: Match<String>) -> Query { .init(.match("a_name", match)) }
    }
    struct Sort: DatabaseSort {
        let expression: SortExpression<Tag>
        init(_ expression: SortExpression<Tag>) { self.expression = expression }
    }
}

final class Folder: DatabaseObject, IdentifiableDatabaseObject, SoftDeletable {
    typealias Schema = CoreTestSchema
    static var idKey: String { "a_id" }
    static var softDeletion: SoftDeletion { .flag("a_deleted") }
    let id: String
    var isZombie: Bool { false }
    var isSoftDeleted: Bool { false }
    var softDeletionDate: Date? { nil }
    init(id: String) { self.id = id }
    struct Query: DatabaseQuery {
        let expression: QueryExpression<Folder>
        init(_ expression: QueryExpression<Folder>) { self.expression = expression }
        static func name(_ match: Match<String>) -> Query { .init(.match("a_name", match)) }
    }
    struct Sort: DatabaseSort {
        let expression: SortExpression<Folder>
        init(_ expression: SortExpression<Folder>) { self.expression = expression }
    }
}

/// The query tree the engines render: built by the typed members, its values in stored form.
struct QueryTreeTests {

    @Test("A match erases to its stored values: raw values, optionals, the nil storage")
    func erasedMatches() throws {
        guard case .compare(.equal, let value) = Match<Note.Kind>.equal(.marker).erased else { Issue.record("not a comparison"); return }
        #expect(value as? String == "marker")
        guard case .membership(let values, let negated) = Match<Note.Kind>.notIn([.note, .marker]).erased else { Issue.record("not a membership"); return }
        #expect(values.map { $0 as? String } == ["note", "marker"] && negated)
        guard case .null(let isNil, let nilStorage) = Match<Double?>.isNil.erased else { Issue.record("not a null check"); return }
        #expect(isNil && nilStorage == nil)
        guard case .compare(.greaterThan, let bound) = Match<Double?>.greaterThan(2).erased else { Issue.record("not a comparison"); return }
        #expect(bound as? Double == 2)
        guard case .text(.contains, let text, let options) = Match<String>.contains("x", .caseInsensitive).erased else { Issue.record("not a text match"); return }
        #expect(text == "x" && options.isCaseInsensitive)
    }

    @Test("Queries compose: the operators, the lists, the soft-deletion flag carried by the booleans")
    func composition() throws {
        let both = Note.Query.text(.equal("a")) && Note.Query.kind(.equal(.marker))
        guard case .and(let nodes) = both.expression.node else { Issue.record("not an and"); return }
        #expect(nodes.count == 2 && both.expression.mentions(key: "a_text") && both.expression.mentions(key: "a_kind"))
        #expect(!both.expression.mentions(key: "a_score"))

        let either = Note.Query.any(of: [.text(.equal("a")), .text(.equal("b")), .text(.equal("c"))])
        guard case .or(let branches)? = either?.expression.node else { Issue.record("not an or"); return }
        #expect(branches.count == 2) // folded pairwise: (a OR b) OR c
        #expect(Note.Query.all(of: []) == nil)

        let negated = !Note.Query.text(.equal("a"))
        guard case .not = negated.expression.node else { Issue.record("not a not"); return }

        let deleted = Folder.Query.deleted(true)
        #expect(deleted.expression.includesSoftDeleted)
        guard case .softDeletion("a_deleted", .flag("a_deleted"), true) = deleted.expression.node else { Issue.record("not the mark"); return }
        let combined = deleted && Folder.Query.name(.equal("x"))
        #expect(combined.expression.includesSoftDeleted)
        #expect(!Folder.Query.name(.equal("x")).expression.includesSoftDeleted)
        #expect(Folder.Query.name(.equal("x")).withDeleted().expression.includesSoftDeleted)
        guard case .none = Folder.Query.deleted(Match<Date>.lessThan(Date())).expression.node else { Issue.record("a flag entity has no deletion date"); return }
    }

    @Test("Relations and collections keep the target entity and the inner tree")
    func relationsAndCollections() throws {
        let relation = Note.Query.folder(.name(.equal("Inbox")))
        guard case .relation("r_folder", let target, let inner) = relation.expression.node else { Issue.record("not a relation"); return }
        #expect(target.map(ObjectIdentifier.init) == ObjectIdentifier(Folder.self))
        guard case .leaf("a_name", .compare(.equal, let name)) = inner else { Issue.record("inner not a leaf"); return }
        #expect(name as? String == "Inbox")
        #expect(!relation.expression.mentions(key: "a_name")) // the target's key, not the note's

        let tagged = Note.Query.tags(.any(.name(.hasPrefix("cam"))))
        guard case .collection("r_tags", let element, .any(let condition)) = tagged.expression.node else { Issue.record("not a collection"); return }
        #expect(ObjectIdentifier(element) == ObjectIdentifier(Tag.self))
        guard case .leaf("a_name", .text(.hasPrefix, "cam", [])) = condition else { Issue.record("inner not the prefix"); return }
        guard case .collection(_, _, .count(.compare(.greaterThan, let count))) = Note.Query.tags(.count(.greaterThan(2))).expression.node else { Issue.record("not a count"); return }
        #expect(count as? Int == 2)
        guard case .collection(_, _, .count(.compare(.equal, let zero))) = Note.Query.tags(.isEmpty).expression.node else { Issue.record("not empty"); return }
        #expect(zero as? Int == 0)
    }

    @Test("The identifier members, the fields and the sorts")
    func identifiersFieldsSorts() throws {
        guard case .leaf("a_id", .compare(.equal, let id)) = Note.Query.id("n1").expression.node else { Issue.record("not the id"); return }
        #expect(id as? String == "n1")
        guard case .leaf("a_id", .membership(let ids, false)) = Note.Query.ids(["a", "b"]).expression.node else { Issue.record("not the ids"); return }
        #expect(ids.count == 2)
        guard case .leaf("a_text", .compare(.greaterThan, _)) = (Note.text > "m").expression.node else { Issue.record("not the field"); return }
        #expect(Note.id.key == "a_id")
        #expect(Note.Sort.text.descending.expression.ascending == false && Note.Sort.text.expression.key == "a_text")
        #expect(Note.Sort.id.expression.key == "a_id")
        #expect(Note.Sort.text.comparing(.localizedStandard).expression.stringComparison == .localizedStandard)
    }

    @Test("A request is a value: narrowed, sorted and limited without touching the original")
    func requests() throws {
        let request = Request<Note>(matching: .text(.equal("a")), sortedBy: [.text])
        let narrowed = request.filtered(by: .kind(.equal(.marker))).limited(to: 3).sorted(by: [.text.descending])
        #expect(request.limit == nil && request.sorts.count == 1 && request.sorts[0].expression.ascending)
        #expect(narrowed.limit == 3 && narrowed.sorts[0].expression.ascending == false)
        guard case .and? = narrowed.query?.expression.node else { Issue.record("not narrowed"); return }
        #expect(Request<Note>(matching: [Note.Query]()).query == nil)
    }

    @Test("A coded column compares against the coder's encoding")
    func codedMatches() throws {
        enum TagsCoder: StorageCoder {
            static func decode(_ stored: String?) -> [String] { stored?.split(separator: ",").map(String.init) ?? [] }
            static func encode(_ value: [String]) -> String? { value.isEmpty ? nil : value.joined(separator: ",") }
        }
        let encoded = Match<[String]>.equal(["a", "b"]).encoded(by: TagsCoder.self)
        guard case .compare(.equal, let stored) = encoded.erased else { Issue.record("not a comparison"); return }
        #expect(stored as? String == "a,b")
        guard case .compare(.equal, let empty) = Match<[String]>.isEmpty.encoded(by: TagsCoder.self).erased else { Issue.record("not a comparison"); return }
        #expect(empty == nil)
    }
}
