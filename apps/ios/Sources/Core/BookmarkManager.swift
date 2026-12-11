import Foundation

/// Persists and restores iOS security-scoped bookmarks for user-picked folders and files
/// so Rust's `std::fs` can continue reading local music libraries across app launches.
final class BookmarkManager {
    static let shared = BookmarkManager()

    private let defaultsKey = "MusicPlayer.SecurityScopedBookmarks.v1"
    private let lock = NSLock()
    private var activeURLs: [URL] = []

    private init() {}

    @discardableResult
    func retainAccess(to url: URL, persistBookmark: Bool) -> String {
        _ = url.startAccessingSecurityScopedResource()

        lock.lock()
        if !activeURLs.contains(url) {
            activeURLs.append(url)
        }
        lock.unlock()

        if persistBookmark,
           let bookmark = try? url.bookmarkData(
               options: .minimalBookmark,
               includingResourceValuesForKeys: nil,
               relativeTo: nil
           )
        {
            let defaults = UserDefaults.standard
            var saved = (defaults.dictionary(forKey: defaultsKey) as? [String: Data]) ?? [:]
            saved[url.path] = bookmark
            defaults.set(saved, forKey: defaultsKey)
        }

        return url.path
    }

    func restoreAll() {
        let defaults = UserDefaults.standard
        guard let saved = defaults.dictionary(forKey: defaultsKey) as? [String: Data],
              !saved.isEmpty
        else { return }

        var refreshed = saved
        var changed = false

        for (key, data) in saved {
            var isStale = false
            guard let url = try? URL(
                resolvingBookmarkData: data,
                options: [],
                relativeTo: nil,
                bookmarkDataIsStale: &isStale
            ) else { continue }

            _ = retainAccess(to: url, persistBookmark: false)

            if isStale,
               let updated = try? url.bookmarkData(
                   options: .minimalBookmark,
                   includingResourceValuesForKeys: nil,
                   relativeTo: nil
               )
            {
                refreshed[key] = updated
                changed = true
            }
        }

        if changed {
            defaults.set(refreshed, forKey: defaultsKey)
        }
    }
}
