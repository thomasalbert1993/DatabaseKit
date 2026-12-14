import XCTest
import SwiftSyntax
import SwiftParser
@testable import DatabaseKitMacrosPlugin

final class RelationshipOrderTests: XCTestCase {

    private func annotation(_ source: String) throws -> AttributeAnnotation {
        let file = Parser.parse(source: source)
        let variable = try XCTUnwrap(file.statements.first?.item.as(VariableDeclSyntax.self))
        let attribute = try XCTUnwrap(variable.attributes.first?.as(AttributeSyntax.self))
        return try AttributeAnnotation(variable, attribute: attribute, role: .relationship)
    }

    func testToManyReadsUnorderedByDefault() throws {
        let plain = try annotation("@Relationship var cues: [Cue]")
        XCTAssertFalse(plain.isSorted)
        XCTAssertNil(plain.explicitStorageName)
    }

    func testSortedOrderAndStorageNameCombine() throws {
        let sorted = try annotation("@Relationship(.sorted) var cues: [Cue]")
        XCTAssertTrue(sorted.isSorted)
        XCTAssertNil(sorted.explicitStorageName)

        let named = try annotation(#"@Relationship(.sorted, "r_cues") var cues: [Cue]"#)
        XCTAssertTrue(named.isSorted)
        XCTAssertEqual(named.explicitStorageName, "r_cues")

        let nameOnly = try annotation(#"@Relationship("r_cues") var cues: [Cue]"#)
        XCTAssertFalse(nameOnly.isSorted)
        XCTAssertEqual(nameOnly.explicitStorageName, "r_cues")
    }

    func testUnfilteredCombinesWithTheOrderAndTheStorageName() throws {
        let plain = try annotation("@Relationship var cues: [Cue]")
        XCTAssertFalse(plain.isUnfiltered)

        let unfiltered = try annotation("@Relationship(.unfiltered) var cue: Cue?")
        XCTAssertTrue(unfiltered.isUnfiltered)
        XCTAssertFalse(unfiltered.isSorted)

        let all = try annotation(#"@Relationship(.sorted, .unfiltered, "r_cues", access: .readWrite) var cues: [Cue]"#)
        XCTAssertTrue(all.isSorted)
        XCTAssertTrue(all.isUnfiltered)
        XCTAssertEqual(all.explicitStorageName, "r_cues")
        XCTAssertTrue(all.isReadWrite)
    }

    func testRelationshipThroughAKeyPathNeedsItsRootAndNoOrder() throws {
        let toOne = try annotation(#"@Relationship(through: \Link.asset) var position: Position?"#)
        XCTAssertEqual(toOne.relationshipTarget, "Link") // the column is typed by the root of the key path
        XCTAssertEqual(toOne.throughTargetsType, "Link?")
        let toMany = try annotation(#"@Relationship(through: \Link.asset) var rentals: [Rental]"#)
        XCTAssertEqual(toMany.relationshipTarget, "Link")
        XCTAssertTrue(toMany.isToMany)
        XCTAssertEqual(toMany.throughTargetsType, "[Link]")

        XCTAssertThrowsError(try annotation(#"@Relationship(through: \.asset) var position: Position?"#)) { error in
            guard case .throughWithoutRoot = error as? AttributeAnnotation.Failure else { return XCTFail("\(error)") }
        }
        XCTAssertThrowsError(try annotation(#"@Relationship(.sorted, through: \Link.asset) var rentals: [Rental]"#)) { error in
            guard case .throughSorted = error as? AttributeAnnotation.Failure else { return XCTFail("\(error)") }
        }
    }
}
