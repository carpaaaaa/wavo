import Foundation

/// Gli elenchi a pagine: il server dà `{ items, next_cursor }` e il cursore è opaco. Qui ci sono i due modi comodi
/// di scorrerli: tutto insieme, o una pagina alla volta mentre arrivano.
public enum Pagination {
    /// Tutte le voci, pagina dopo pagina, fino all'ultima o a `maxItems`.
    ///
    ///     let playlists = try await Pagination.collect { cursor in try await client.playlists(cursor: cursor) }
    public static func collect<Item: Sendable>(maxItems: Int? = nil,
                                               _ fetch: @Sendable (_ cursor: String?) async throws -> Page<Item>) async throws -> [Item] {
        var all: [Item] = []
        var cursor: String?
        repeat {
            try Task.checkCancellation()
            let page = try await fetch(cursor)
            all.append(contentsOf: page.items)
            // Un cursore che torna uguale non porterebbe mai in fondo: ci si ferma.
            if page.nextCursor == cursor { break }
            cursor = page.nextCursor
            if let maxItems, all.count >= maxItems { return Array(all.prefix(maxItems)) }
        } while cursor != nil
        return all
    }

    /// Le pagine una alla volta, mentre arrivano: per riempire un elenco lungo senza aspettare l'ultima.
    public static func pages<Item: Sendable>(_ fetch: @escaping @Sendable (_ cursor: String?) async throws -> Page<Item>) -> AsyncThrowingStream<Page<Item>, Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                var cursor: String?
                do {
                    repeat {
                        try Task.checkCancellation()
                        let page = try await fetch(cursor)
                        continuation.yield(page)
                        if page.nextCursor == cursor { break }
                        cursor = page.nextCursor
                    } while cursor != nil
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }
}
