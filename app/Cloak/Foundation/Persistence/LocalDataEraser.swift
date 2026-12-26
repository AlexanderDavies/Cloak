import Foundation
import GRDB

/// Deletes what the app keeps on this iPhone, apart from the saved sign-in, which its session deletes.
protocol LocalDataErasing: Sendable {
    /// Leaves the stored data unreadable for good. When it throws, nothing has changed.
    func deleteKey() throws
    /// Deletes the data itself and ends all access to it. It does as much as it can, then throws the first error.
    func deleteData() throws
}

struct LocalDataEraser: LocalDataErasing {
    private let database: DatabaseQueue
    private let location: DatabaseLocation
    private let webCache: URLCache
    private let cookies: HTTPCookieStorage

    /// - Parameter database: the open database at `location`.
    init(database: DatabaseQueue, location: DatabaseLocation, webCache: URLCache, cookies: HTTPCookieStorage) {
        self.database = database
        self.location = location
        self.webCache = webCache
        self.cookies = cookies
    }

    func deleteKey() throws {
        try EncryptedDatabase.deleteKey(in: location)
    }

    /// The database is closed first: work still holding it then fails, rather than writing beside the next one.
    func deleteData() throws {
        let closing = Result { try database.close() }
        let deleting = Result { try EncryptedDatabase.deleteFiles(in: location) }
        webCache.removeAllCachedResponses()
        cookies.cookies?.forEach(cookies.deleteCookie)
        try closing.get()
        try deleting.get()
    }
}
