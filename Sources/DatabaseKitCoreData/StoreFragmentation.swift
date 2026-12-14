#if canImport(CoreData)
import Foundation

/// The free space of a SQLite store, read from its file header without opening it: the pages of
/// its free list, which SQLite keeps for later writes rather than giving them back to the system.
///
/// In WAL mode, the header lags behind the changes not yet checkpointed: a close enough measure to
/// decide on a vacuum.
struct StoreFragmentation: Equatable {

    /// The size of a page, in bytes.
    let pageSize: Int
    /// The number of pages of the file.
    let pageCount: Int
    /// The number of free pages.
    let freePageCount: Int

    /// The size of the file, in bytes.
    var size: Int {
        pageSize * pageCount
    }

    /// The free space, in bytes.
    var freeBytes: Int {
        pageSize * freePageCount
    }

    /// The share of the file the free pages make up.
    var freeRatio: Double {
        pageCount > 0 ? Double(freePageCount) / Double(pageCount) : 0
    }

    init(pageSize: Int, pageCount: Int, freePageCount: Int) {
        self.pageSize = pageSize
        self.pageCount = pageCount
        self.freePageCount = freePageCount
    }

    /// Reads the header of a SQLite file (https://www.sqlite.org/fileformat.html#the_database_header).
    ///
    /// - Returns: `nil` when the file can't be read or isn't a SQLite database.
    init?(storeAt url: URL) {
        guard let handle = try? FileHandle(forReadingFrom: url) else {
            return nil
        }
        defer { try? handle.close() }
        guard let data = try? handle.read(upToCount: 100), data.count == 100 else {
            return nil
        }
        let header = [UInt8](data)
        guard header[0..<16].elementsEqual(Array("SQLite format 3\0".utf8)) else {
            return nil
        }

        func bigEndian(at offset: Int, count: Int) -> Int {
            header[offset..<(offset + count)].reduce(0) { $0 << 8 | Int($1) }
        }

        let rawPageSize = bigEndian(at: 16, count: 2)
        let pageSize = rawPageSize == 1 ? 65_536 : rawPageSize
        guard pageSize >= 512 else {
            return nil
        }

        // The page count of the header is valid only when written by the same change as its
        // "version-valid-for" number; otherwise, the file's size tells it.
        var pageCount = bigEndian(at: 28, count: 4)
        if pageCount == 0 || bigEndian(at: 92, count: 4) != bigEndian(at: 24, count: 4) {
            let fileSize = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int) ?? 0 // `URL` caches its resource values
            pageCount = fileSize / pageSize
        }

        self.init(pageSize: pageSize, pageCount: pageCount, freePageCount: bigEndian(at: 36, count: 4))
    }
}
#endif
