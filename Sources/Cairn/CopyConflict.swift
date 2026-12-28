import Foundation

struct CopyConflict: Identifiable, Sendable {
    enum Choice: Sendable { case skip, keepBoth, replace }
    struct Skipped: Error {}
    struct Replacement: Sendable {
        let from: URL
        let source: LocalVersion
        let destination: LocalVersion

        init?(_ item: Transfer) {
            guard let from = item.source.url, let to = item.destination.url,
                  let source = try? LocalVersion(from), source.regular,
                  let destination = try? LocalVersion(to), destination.regular,
                  !source.sameItem(as:destination) else { return nil }
            self.from = from
            self.source = source
            self.destination = destination
        }
    }

    var id: UUID { item.id }
    let item: Transfer
    let replacement: Replacement?
    let multiple: Bool

    // Shared only by the serial worker for one copy request. Never serialize
    // consent to replace a file or carry it over to Retry.
    final class Batch: @unchecked Sendable {
        let destinations: Set<Place>
        let multiple: Bool
        var choice: Choice?

        init(_ items: [Transfer]) {
            destinations = Set(items.map(\.destination))
            multiple = items.count > 1
        }
    }
}

extension TransferControl {
    func resolve(_ item: inout Transfer, directory: @autoclosure () throws -> Bool,
                 exists: (Place) throws -> Bool) throws -> CopyConflict.Replacement? {
        guard let batch, !item.moving, item.partial == nil else {
            throw Problem(tr("error.exists",["name":item.destination.title]))
        }
        let conflict = CopyConflict(item:item,replacement:.init(item),multiple:batch.multiple)
        let choice: CopyConflict.Choice
        if let saved = batch.choice, saved != .replace || conflict.replacement != nil {
            choice = saved
        } else {
            let response = try ask(conflict)
            choice = response.choice
            if response.all { batch.choice = choice }
        }
        try checkpoint()
        switch choice {
        case .skip: throw CopyConflict.Skipped()
        case .keepBoth:
            let parent = item.destination.parent
            let name = try Storage.duplicateName(item.destination.title,folder:directory(),suffix:tr("duplicate.copy")) { name in
                try checkpoint()
                let candidate = parent.child(name)
                if batch.destinations.contains(candidate) { return true }
                return try exists(candidate)
            }
            item.destination = parent.child(name)
            redirected = item.destination
            return nil
        case .replace:
            guard let replacement = conflict.replacement else { throw Problem(tr("error.update")) }
            return replacement
        }
    }
}
