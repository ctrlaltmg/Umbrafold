import Foundation

/// Decides which items are skipped, from patterns like "node_modules/", "*.log" or "/build".
struct ExcludeRules: Sendable {
    private struct Pattern {
        let text: String
        let foldersOnly: Bool
        let fromRoot: Bool
        let hasFolder: Bool
    }

    // Plain names are looked up in sets, since most patterns are plain names.
    private var names: Set<String> = []
    private var folderNames: Set<String> = []
    private var patterns: [Pattern] = []

    init(_ excludes: [String]) {
        for exclude in excludes {
            var text = exclude.trimmingCharacters(in: .whitespaces)
            let foldersOnly = text.hasSuffix("/")
            while text.hasSuffix("/") { text.removeLast() }
            let fromRoot = text.hasPrefix("/")
            while text.hasPrefix("/") { text.removeFirst() }
            guard !text.isEmpty else { continue }

            if fromRoot || text.contains(where: { "/*?[\\".contains($0) }) {
                patterns.append(
                    Pattern(text: text, foldersOnly: foldersOnly, fromRoot: fromRoot, hasFolder: text.contains("/"))
                )
            } else if foldersOnly {
                folderNames.insert(text)
            } else {
                names.insert(text)
            }
        }
    }

    /// Whether an item is skipped. `path` is relative to the source folder.
    func skips(_ path: String, name: String, isFolder: Bool) -> Bool {
        if names.contains(name) || (isFolder && folderNames.contains(name)) { return true }
        return patterns.contains { pattern in
            guard isFolder || !pattern.foldersOnly else { return false }
            if pattern.fromRoot { return matches(pattern.text, path) }
            if pattern.hasFolder {
                return matches(pattern.text, path) || matches("*/" + pattern.text, path, deep: true)
            }
            return matches(pattern.text, name)
        }
    }

    /// Whether an item or any folder it's in is skipped.
    func skipsAnyPart(of path: String) -> Bool {
        let parts = path.split(separator: "/").map(String.init)
        var current = ""
        for (index, part) in parts.enumerated() {
            current = Paths.join(current, part)
            // It's unknown whether the last part is a folder. Assuming a file at worst checks a folder needlessly.
            if skips(current, name: part, isFolder: index < parts.count - 1) { return true }
        }
        return false
    }

    /// "*" stops at folder boundaries, "**" doesn't.
    private func matches(_ pattern: String, _ text: String, deep: Bool = false) -> Bool {
        fnmatch(pattern, text, deep || pattern.contains("**") ? 0 : FNM_PATHNAME) == 0
    }
}
