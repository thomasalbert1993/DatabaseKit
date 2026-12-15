import Foundation
import Testing
import DatabaseKitGRDB
import DatabaseKitGRDBTestSupport

/// The text operators with options, as Core Data's `[cd]`: the diacritics and the case ignored on both sides when
/// asked (beyond ASCII), kept otherwise.
struct TextFoldingTests {

    let database = Database<TestSchema>.ephemeral()

    init() throws {
        try database.setup()
        try database.performAndSave { context throws in
            for (id, name) in [("i1", "Crème brûlée"), ("i2", "creme brulee"), ("i3", "ÉCLAIR"), ("i4", "Éclair au café")] {
                try TestItem.create(id: id, in: context).name = name
            }
        }
    }

    private func ids(_ query: TestItem.Query) throws -> [String] {
        try database.perform { context throws in
            try TestItem.fetch(matching: query, sortedBy: [.id], in: context).map(\.id)
        }
    }

    @Test("Without options, the accents and the case count")
    func sensitive() throws {
        #expect(try ids(.name(.contains("creme"))) == ["i2"])
        #expect(try ids(.name(.contains("Crème"))) == ["i1"])
        #expect(try ids(.name(.hasPrefix("É"))) == ["i3", "i4"])
        #expect(try ids(.name(.hasSuffix("café"))) == ["i4"])
    }

    @Test("Diacritic-insensitive: an accent on either side ignored, the case kept")
    func diacriticInsensitive() throws {
        #expect(try ids(.name(.contains("brulee", .diacriticInsensitive))) == ["i1", "i2"])
        #expect(try ids(.name(.contains("brûlée", .diacriticInsensitive))) == ["i1", "i2"])
        #expect(try ids(.name(.contains("creme", .diacriticInsensitive))) == ["i2"]) // the case kept
        #expect(try ids(.name(.contains("CREME", .diacriticInsensitive))) == [])
        #expect(try ids(.name(.hasPrefix("Ec", .diacriticInsensitive))) == ["i4"])
        #expect(try ids(.name(.hasSuffix("cafe", .diacriticInsensitive))) == ["i4"])
        #expect(try ids(.name(.like("*brul*", .diacriticInsensitive))) == ["i1", "i2"])
        #expect(try ids(.name(.matches("^[Cc]reme.*", .diacriticInsensitive))) == ["i1", "i2"])
    }

    @Test("Case-insensitive beyond ASCII: an accented capital matches its lowercase, the accents kept")
    func caseInsensitive() throws {
        #expect(try ids(.name(.hasPrefix("éclair", .caseInsensitive))) == ["i3", "i4"])
        #expect(try ids(.name(.contains("CRÈME", .caseInsensitive))) == ["i1"])
        #expect(try ids(.name(.matches("^É.*CAFÉ$", .caseInsensitive))) == ["i4"])
    }

    @Test("Both: the accents and the case ignored, as `[cd]`")
    func both() throws {
        #expect(try ids(.name(.contains("CREME", [.caseInsensitive, .diacriticInsensitive]))) == ["i1", "i2"])
        #expect(try ids(.name(.hasPrefix("eclair", [.caseInsensitive, .diacriticInsensitive]))) == ["i3", "i4"])
        #expect(try ids(.name(.hasSuffix("CAFE", [.caseInsensitive, .diacriticInsensitive]))) == ["i4"])
    }
}
