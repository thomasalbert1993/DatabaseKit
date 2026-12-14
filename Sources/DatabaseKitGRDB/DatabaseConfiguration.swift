import Foundation

/// How a `Database` opens its store.
public struct DatabaseConfiguration: Sendable {

    /// Where the store lives.
    public enum Storage: Sendable, Hashable {
        /// A SQLite file: at the URL, or `<name>.sqlite` in the application support directory
        /// when `nil`.
        case persistent(url: URL?)
        /// An in-memory store: nothing persists, every connection of the database shares it.
        case ephemeral
    }

    /// The name of the database: its file name without extension, and its logs' prefix.
    public var name: String

    /// Where the store lives, `.persistent(url: nil)` by default.
    public var storage: Storage

    /// A store copied in place when the store file doesn't exist, and again after every
    /// recreation. A failed copy is logged and the store opens empty.
    public var seedStoreURL: URL?

    /// Where the database logs, `nil` for silence.
    public var logger: (any DatabaseLogging)?

    /// Called by `clear()` before the store is recreated.
    public var willClear: (@Sendable () -> Void)?

    /// Called by `clear()` once the store is recreated.
    public var didClear: (@Sendable () -> Void)?

    /// Whether the foreign keys are checked at the end of every write (debug builds): a deferred
    /// constraint fails at the commit with no row named; checked before, the stack is meaningful.
    public var checksForeignKeys: Bool

    /// Creates a configuration.
    public init(
        name: String,
        storage: Storage = .persistent(url: nil),
        seedStoreURL: URL? = nil,
        logger: (any DatabaseLogging)? = nil,
        willClear: (@Sendable () -> Void)? = nil,
        didClear: (@Sendable () -> Void)? = nil,
        checksForeignKeys: Bool = true
    ) {
        self.name = name
        self.storage = storage
        self.seedStoreURL = seedStoreURL
        self.logger = logger
        self.willClear = willClear
        self.didClear = didClear
        self.checksForeignKeys = checksForeignKeys
    }

    /// The URL of a persistent store, `nil` for an ephemeral one.
    var storeURL: URL? {
        switch storage {
            case .persistent(let url?):
                return url
            case .persistent(nil):
                let directory = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first ?? URL(fileURLWithPath: NSTemporaryDirectory())
                return directory.appendingPathComponent(name + ".sqlite")
            case .ephemeral:
                return nil
        }
    }
}

/// What `setup()` did.
public enum SetupOutcome: Sendable, Hashable {
    /// The store opened, or was already open.
    case loaded
    /// The store couldn't be opened, and was destroyed and recreated.
    case recreatedAfterLoadFailure
}
