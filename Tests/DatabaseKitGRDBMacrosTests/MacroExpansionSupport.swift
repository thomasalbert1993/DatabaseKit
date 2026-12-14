import Foundation
import XCTest
import SwiftSyntax
import SwiftParser
import SwiftDiagnostics
import SwiftSyntaxMacros
import SwiftSyntaxMacroExpansion
import DatabaseKitGRDBMacrosPlugin

/// The macros under test, by the names the sources use.
let testMacros: [String: any Macro.Type] = [
    "Entity": EntityMacro.self,
    "Attribute": AttributeMacro.self,
    "Relationship": RelationshipMacro.self,
    "Stored": StoredMacro.self,
    "StorageOnly": StorageOnlyMacro.self
]

/// Expands the macros of a source and returns the expansion with the diagnostics.
func expand(_ source: String) -> (expanded: String, diagnostics: [Diagnostic]) {
    let file = Parser.parse(source: source)
    // One context per expansion, given the lexical context of its node: the accessor macros read
    // the enclosing class's `@Entity` through it
    final class Contexts { var all: [BasicMacroExpansionContext] = [] }
    let contexts = Contexts()
    let expanded = file.expand(macros: testMacros, contextGenerator: { node in
        let context = BasicMacroExpansionContext(lexicalContext: node.allMacroLexicalContexts(), sourceFiles: [file: .init(moduleName: "Tests", fullFilePath: "Entity.swift")])
        contexts.all.append(context)
        return context
    }, indentationWidth: .spaces(4))
    return (expanded.description, contexts.all.flatMap(\.diagnostics))
}

/// The messages of the diagnostics an expansion emits (the nodes of an accessor expansion are
/// detached from the file, their positions mean nothing).
func diagnosticMessages(of source: String) -> [String] {
    expand(source).diagnostics.map(\.message)
}

/// Checks an expansion against a fixture (`Fixtures/<name>.swift`): recorded when
/// `DATABASEKIT_RECORD_FIXTURES` is set, compared otherwise.
func assertExpansionMatchesFixture(_ source: String, _ name: String, file: StaticString = #filePath, line: UInt = #line) {
    let (expanded, diagnostics) = expand(source)
    XCTAssertTrue(diagnostics.isEmpty, "Unexpected diagnostics: \(diagnostics.map(\.message))", file: file, line: line)
    let fixtureURL = URL(fileURLWithPath: "\(file)").deletingLastPathComponent().appendingPathComponent("Fixtures/\(name).swift")
    if ProcessInfo.processInfo.environment["DATABASEKIT_RECORD_FIXTURES"] != nil {
        try? FileManager.default.createDirectory(at: fixtureURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? expanded.write(to: fixtureURL, atomically: true, encoding: .utf8)
        return
    }
    guard let expected = try? String(contentsOf: fixtureURL, encoding: .utf8) else {
        XCTFail("No fixture at \(fixtureURL.path): run the tests with DATABASEKIT_RECORD_FIXTURES=1 to record it", file: file, line: line)
        return
    }
    if expected != expanded {
        let expectedLines = expected.components(separatedBy: "\n")
        let actualLines = expanded.components(separatedBy: "\n")
        let firstDifference = zip(expectedLines, actualLines).enumerated().first { $0.element.0 != $0.element.1 }?.offset ?? min(expectedLines.count, actualLines.count)
        XCTFail("The expansion differs from \(name).swift at line \(firstDifference + 1):\n  expected: \(expectedLines[safe: firstDifference] ?? "<end>")\n  actual:   \(actualLines[safe: firstDifference] ?? "<end>")", file: file, line: line)
    }
}

extension Array {
    subscript(safe index: Int) -> Element? {
        indices.contains(index) ? self[index] : nil
    }
}
