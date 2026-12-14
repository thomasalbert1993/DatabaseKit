import XCTest
import DatabaseKitGRDBMacrosPlugin

/// `@Stored` over a hand-written record: the accessor reads the column the key path names, on the
/// class's record (`lensRecord` on a sub-entity), with the fallback and the setter when asked.
final class StoredMacroTests: XCTestCase {

    func testReadsTheRecordColumnNamedByTheKeyPath() {
        let (expanded, diagnostics) = expand(
            """
            final class Note: DatabaseEntity, DatabaseObject {
                @Stored(\\Note.Record.a_kind, default: Kind.note, access: .readWrite) var kind: Kind
                @Stored(\\Note.Record.a_pinned) var isPinned: Bool
            }
            """
        )
        XCTAssertTrue(diagnostics.isEmpty, "\(diagnostics.map(\.message))")
        XCTAssertTrue(expanded.contains("DatabaseKitGRDB.StoredAccessor.read(self.record.a_kind, default: Kind.note)"), expanded)
        XCTAssertTrue(expanded.contains("self.record.a_kind = DatabaseKitGRDB.StoredAccessor.write(newValue)"), expanded)
        XCTAssertTrue(expanded.contains("DatabaseKitGRDB.StoredAccessor.read(self.record.a_pinned)"), expanded)
        XCTAssertFalse(expanded.contains("self.record.a_pinned = "), "read-only by default")
    }

    func testReadsTheSubEntityRecord() {
        let (expanded, diagnostics) = expand(
            """
            @Entity(parent: Asset.self)
            final class Lens: Asset {
                @Attribute var mount: String
                @Stored(\\Lens.Record.a_focal) var focal: Int
            }
            """
        )
        XCTAssertTrue(diagnostics.isEmpty, "\(diagnostics.map(\.message))")
        XCTAssertTrue(expanded.contains("DatabaseKitGRDB.StoredAccessor.read(self.lensRecord.a_focal)"), expanded)
    }
}
