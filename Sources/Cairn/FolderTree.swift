import Foundation
import Observation

@MainActor @Observable final class FolderTree {
    struct Row: Identifiable {
        let id: Place
        let depth: Int
    }

    private(set) var roots = [Place]()
    private(set) var expanded = Set<Place>()
    private(set) var children = [Place:[Place]]()
    private(set) var errors = [Place:String]()
    private(set) var loading = [Place:Task<Void,Never>]()
    var cursor: Place?
    var focused = false
    private var hidden = false

    // A mounted drive or iCloud may also appear underneath the startup disk.
    // Always give it a single, top-level row.
    var rows: [Row] {
        var result = [Row]()
        let top = Set(roots)
        func append(_ place: Place, depth: Int) {
            result.append(Row(id:place,depth:depth))
            guard expanded.contains(place), let items = children[place] else { return }
            for child in items where !top.contains(child) { append(child,depth:depth + 1) }
        }
        for root in roots { append(root,depth:0) }
        return result
    }

    func configure(roots newRoots: [Place], hidden: Bool) {
        for root in roots where !newRoots.contains(root) { collapse(root) }
        roots = newRoots
        if let cursor, !roots.contains(where:{ $0.containsPath(cursor) }) { self.cursor = nil }
        self.hidden = hidden
        refresh()
    }

    func pause() {
        for task in loading.values { task.cancel() }
        loading.removeAll()
        focused = false
    }

    func collapse(_ place: Place) {
        // A path nested under this branch may belong to a separate top-level drive.
        let nested = roots.filter { $0 != place && place.containsPath($0) }
        func includes(_ item: Place) -> Bool {
            place.containsPath(item) && !nested.contains(where:{ $0.containsPath(item) })
        }
        for item in expanded where includes(item) {
            loading.removeValue(forKey:item)?.cancel()
            expanded.remove(item)
            children[item] = nil
            errors[item] = nil
        }
        if let cursor, includes(cursor) { self.cursor = place }
    }

    func isLeaf(_ place: Place) -> Bool {
        children[place]?.isEmpty == true && loading[place] == nil
    }

    func toggle(_ place: Place) {
        if expanded.contains(place) { collapse(place) } else { load(place) }
    }

    func refresh() {
        for item in expanded { load(item) }
    }

    func load(_ place: Place) {
        guard place.remote == nil || place.isSSH else { return }
        expanded.insert(place)
        errors[place] = nil
        loading[place]?.cancel()
        let hidden = hidden
        loading[place] = Task { [weak self] in
            do {
                let items = try await Tool.browse { try Storage.folders(place,hidden:hidden) }
                guard let self, !Task.isCancelled else { return }
                update(place,items:items)
            } catch {
                guard let self, !Task.isCancelled else { return }
                errors[place] = error.localizedDescription
                update(place,items:nil)
            }
            self?.loading[place] = nil
        }
    }

    private func update(_ place: Place, items: [Place]?) {
        let removed = Set(children[place] ?? []).subtracting(items ?? []).subtracting(roots)
        for child in removed where expanded.contains(child) { collapse(child) }
        if let cursor, removed.contains(cursor) { self.cursor = place }
        children[place] = items
    }

    // Only expand ancestors. A manual collapse or a newer navigation stops the walk.
    func reveal(_ target: Place) async -> Place? {
        let path = target.ancestors
        guard let start = path.lastIndex(where:roots.contains) else { return nil }
        var parent = path[start]
        for next in path.dropFirst(start + 1) {
            guard !Task.isCancelled else { return nil }
            if loading[parent] == nil && children[parent]?.contains(next) != true { load(parent) }
            while let task = loading[parent] {
                await task.value
                if Task.isCancelled { return nil }
            }
            guard expanded.contains(parent) else { return nil }
            guard children[parent]?.contains(next) == true else { return parent }
            parent = next
        }
        return parent
    }
}
