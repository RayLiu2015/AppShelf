import Foundation
import CryptoKit

struct DiscoveryOptions: Codable, Equatable {
    var enabled = true
    var sites = true
    // Missing in libraries saved before 1.2.1.
    var localPages: Bool?
    var includesLocalPages: Bool {
        get { localPages == true }
        set { localPages = newValue }
    }
    var folders: [String] = []
    var ignored: [Exclusion] = []

    struct Exclusion: Codable, Equatable, Identifiable {
        var id: UUID
        let name: String
        var keys: [String]
    }
}

struct Discovered: Codable, Equatable {
    let keys: [String]
    let origins: [String]
    let modified: Double
    let projectOnly: Bool
    let name, project, target: String
    let kind: Kind
    let extras: [Shortcut]

    var date: Date { Date(timeIntervalSince1970:modified) }
    var attribution: String { origins.joined(separator:" · ") }
    var matchingKeys: Set<String> {
        Set(keys + ([target] + extras.map(\.target)).map(DiscoveryIndex.key))
    }
}

struct ScanReport: Decodable {
    let entries: [Discovered]
    let issues: [String]
    let scanned: Int
}

enum DiscoveryIndex {
    static func key(_ path:String) -> String {
        let canonical = Target.canonical(path)
        if Target.site(path) != nil {
            return "url:" + (canonical.hasSuffix("/") ? String(canonical.dropLast()) : canonical)
        }
        return "path:" + SHA256.hash(data:Data(canonical.utf8)).map { String(format:"%02x",$0) }.joined()
    }
}

extension Work {
    var matchingKeys: Set<String> {
        Set(([target] + extras.map(\.target)).map(DiscoveryIndex.key)).union(discovery?.keys ?? [])
    }
    var isProjectOnly: Bool {
        discovery?.projectOnly == true && target == discovery?.target && target == project && isLocal
    }
    var isUnmodifiedDiscovery: Bool {
        guard let old = discovery, !archived, name == old.name, kind == old.kind,
              target == old.target, project == old.project, extras == old.extras,
              group.isEmpty, note.isEmpty, image.isEmpty, glyph.isEmpty else { return false }
        return tint == name.utf8.reduce(0) { ($0 + Int($1)) % 8 }
    }
    var isLocalPage: Bool {
        guard kind == .web || isProjectOnly else { return false }
        if isLocal { return true }
        guard let host = webURL?.host?.lowercased() else { return false }
        return ["localhost","127.0.0.1","::1","[::1]"].contains(host)
    }

    // A project without a built page is opened in Finder, never as an executable.
    func resolved(_ value:String) throws -> URL {
        if value == target && isProjectOnly {
            let dir = local(value)
            guard Target.allowed(dir), (try? dir.resourceValues(forKeys:[.isDirectoryKey]).isDirectory) == true,
                  dir.pathExtension.lowercased() != "app" else { throw ShelfError("找不到网页工程目录。") }
            return dir
        }
        return try Target.resolve(value)
    }

    mutating func adopt(_ result:Discovered) {
        let old = discovery
        let automaticTint = old == nil || (name == old?.name && tint == name.utf8.reduce(0) { ($0 + Int($1)) % 8 })
        if old == nil || name == old?.name { name = result.name }
        if old == nil || kind == old?.kind { kind = result.kind }
        if old == nil || project == old?.project { project = result.project }
        if old == nil || target == old?.target {
            target = result.target
            let custom = extras.filter { !(old?.extras.contains($0) ?? false) }
            let reserved = Set((custom.map(\.target) + [target]).map(Target.canonical))
            extras = custom + result.extras.filter { !reserved.contains(Target.canonical($0.target)) }
        }
        if automaticTint {
            tint = result.name.utf8.reduce(0) { ($0 + Int($1)) % 8 }
        }
        discovery = result
    }
}

extension Library {
    var preferences: DiscoveryOptions {
        get { discovery ?? DiscoveryOptions() }
        set { discovery = newValue }
    }

    // Keep previously imported pages and their opening history reversible. User-selected
    // pages (including favorites, edits and archived entries) remain accessible.
    func hidesLocalPage(_ item:Work) -> Bool {
        !preferences.includesLocalPages && item.discovery != nil && !item.favorite
            && item.isLocalPage && item.isUnmodifiedDiscovery
    }

    mutating func exclude(_ item:Work) {
        preferences.ignored.removeAll { $0.id == item.id }
        preferences.ignored.append(.init(id:item.id,name:item.name,keys:item.matchingKeys.sorted()))
        items.removeAll { $0.id == item.id }
        suggestions.removeAll { $0.id == item.id }
    }

    mutating func incorporate(_ report:ScanReport) -> Int {
        let ignored = Set(preferences.ignored.flatMap(\.keys))
        var byKey: [String:Int] = [:]
        // Manual entries, aliases and archived entries reserve their identities.
        for (i,item) in items.enumerated() {
            for key in item.matchingKeys { byKey[key] = i }
        }
        let oldCount = items.count
        var redundant = Set<Int>()
        var claimed = Set<Int>()
        let primary = Set(report.entries.map { DiscoveryIndex.key($0.target) })
        for entry in report.entries {
            let keys = entry.matchingKeys
            guard ignored.isDisjoint(with:keys) else { continue }
            let index: Int
            let target = DiscoveryIndex.key(entry.target)
            let candidates = Set(keys.compactMap { byKey[$0] }).subtracting(claimed).subtracting(redundant)
            let exact = byKey[target].flatMap { candidates.contains($0) ? $0 : nil }
            if let match = exact ?? candidates.filter({ !primary.contains(DiscoveryIndex.key(items[$0].target)) }).min() {
                index = match
                if items[match].discovery != nil {
                    items[match].adopt(entry)
                    // Formerly distinct versions may now be represented by one card.
                    // Only fold intact automatic entries still reachable from that card.
                    let aliases = Set(items[match].extras.map { DiscoveryIndex.key($0.target) })
                    for other in candidates where other != match {
                        let duplicate = items[other]
                        guard duplicate.isUnmodifiedDiscovery, aliases.contains(DiscoveryIndex.key(duplicate.target)),
                              duplicate.extras.allSatisfy({ aliases.contains(DiscoveryIndex.key($0.target)) }) else { continue }
                        items[match].favorite = items[match].favorite || duplicate.favorite
                        if let opened = duplicate.lastOpened, opened > (items[match].lastOpened ?? .distantPast) {
                            items[match].lastOpened = opened
                        }
                        redundant.insert(other)
                    }
                }
            } else {
                index = items.count
                var item = Work()
                item.adopt(entry)
                items.append(item)
            }
            claimed.insert(index)
            for key in keys { byKey[key] = index }
        }
        suggestions.removeAll { item in item.matchingKeys.contains { byKey[$0] != nil || ignored.contains($0) } }
        let added = items.count - oldCount
        for index in redundant.sorted(by: >) { items.remove(at:index) }
        return added
    }
}
