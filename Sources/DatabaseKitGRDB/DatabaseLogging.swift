import Foundation

/// What a `Database` logs: the failures its logged APIs swallow (`fetchOrEmpty`), the store
/// events (recreated, cleared). `nil` in the configuration keeps it silent.
public protocol DatabaseLogging: Sendable {

    /// An informational line.
    func info(_ message: String)

    /// A failure, with its error when there is one.
    func error(_ message: String, _ error: (any Error)?)
}
