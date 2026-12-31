import SwiftUI
import AppKit

/// What fills the disk apart from the worktrees. Nothing is opened or changed, only sizes are added up.
struct SpacePart: Identifiable, Equatable {
    let id: String, name: String
    var detail = ""
    var bytes: UInt64
    var path: String?                 // shown in the Finder
    var parts: [SpacePart] = []
}

struct SpaceReport: Equatable {
    var parts: [SpacePart] = []
    var whole: UInt64 = 0             // everything in use on the disk that is not a worktree
    var clearable: UInt64 = 0         // macOS gives this up by itself, so the bar counts it as free
    var full = false                  // macOS lets the app look everywhere
    var at = Date()
}

enum Space {
    // MARK: Measuring

    struct Walk { var bytes: UInt64 = 0; var children: [String: UInt64] = [:] }
    /// Adds up a folder and each thing directly in it. Stays on its disk, follows no links, and counts a file with several names once.
    static func walk(_ root: String, skipping: Set<String> = []) -> Walk {
        var out = Walk(), seen = Set<ino_t>()
        guard let c = strdup(root) else { return out }
        defer { free(c) }
        var args: [UnsafeMutablePointer<CChar>?] = [c, nil]
        guard let f = fts_open(&args, FTS_PHYSICAL | FTS_XDEV | FTS_NOCHDIR, nil) else { return out }
        defer { fts_close(f) }
        var child = ""
        while let e = fts_read(f) {
            let kind = Int32(e.pointee.fts_info), level = e.pointee.fts_level
            if kind == FTS_DP { continue }                       // the same folder again, on the way out
            guard kind != FTS_NS, kind != FTS_ERR, let st = e.pointee.fts_statp else { continue }
            if level == 1 { child = String(cString: e.pointee.fts_path).split(separator: "/").last.map(String.init) ?? "" }
            if kind == FTS_D, level > 0, !skipping.isEmpty, skipping.contains(String(cString: e.pointee.fts_path)) { fts_set(f, e, FTS_SKIP); continue }
            if kind != FTS_D, st.pointee.st_nlink > 1, !seen.insert(st.pointee.st_ino).inserted { continue }
            let b = UInt64(max(0, st.pointee.st_blocks)) * 512
            out.bytes += b; if level > 0 { out.children[child, default: 0] += b }
        }
        return out
    }

    /// Room one volume takes of a disk that several share, as macOS counts it.
    static func used(_ volume: String) -> UInt64 {
        var a = attrlist(); a.bitmapcount = u_short(ATTR_BIT_MAP_COUNT); a.volattr = attrgroup_t(ATTR_VOL_INFO) | attrgroup_t(ATTR_VOL_SPACEUSED)
        var b = [UInt8](repeating: 0, count: 64)
        guard getattrlist(volume, &a, &b, b.count, 0) == 0 else { return 0 }
        return b.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: 4, as: UInt64.self) }
    }

    // MARK: What belongs together

    enum Kind: Int, CaseIterable { case files, claude, codex, caches, temporary, apps, appData, hidden, mac }
    static func title(_ k: Kind) -> (String, String) {
        switch k {
        case .files: return ("Your files", "The folders you see in the Finder, without the worktrees")
        case .claude: return ("Claude", "Conversations and what the app keeps")
        case .codex: return ("Codex", "Conversations and what the app keeps")
        case .caches: return ("Caches", "Kept to save time, and made again when needed")
        case .temporary: return ("Temporary files", "macOS clears old ones by itself, most of them at a restart")
        case .apps: return ("Apps", "The apps themselves")
        case .appData: return ("Data of your other apps", "What apps keep in your Library folder")
        case .hidden: return ("Hidden folders", "In your home folder. The Finder does not show them")
        case .mac: return ("macOS", "The system, its updates, and programs for every user")
        }
    }
    /// One place that is measured. A place inside another is counted on its own and left out of the larger one.
    struct Spot { let kind: Kind, path: String; var name: String? = nil, detail = "" }

    static func spots(home: String, folders: [String], cache: String?, temp: String?, full: Bool) -> [Spot] {
        let fm = FileManager.default
        func there(_ p: String) -> Bool { fm.fileExists(atPath: p) }
        func names(_ p: String) -> [String] { ((try? fm.contentsOfDirectory(atPath: p)) ?? []).sorted() }
        let lib = home + "/Library", support = lib + "/Application Support"
        var out = [
            Spot(kind: .claude, path: home + "/.claude/projects", name: "Claude Code conversations", detail: "Everything said and done in each session"),
            Spot(kind: .claude, path: home + "/.claude", name: "Other Claude Code files"),
            Spot(kind: .claude, path: support + "/Claude/vm_bundles", name: "Virtual machine of the Claude app", detail: "Claude can run work in it, apart from your Mac"),
            Spot(kind: .claude, path: support + "/Claude", name: "Other files of the Claude app"),
            Spot(kind: .codex, path: home + "/.codex/sessions", name: "Conversations", detail: "Everything said and done in each session"),
            Spot(kind: .codex, path: home + "/.codex/archived_sessions", name: "Archived conversations"),
            Spot(kind: .codex, path: home + "/.codex/worktrees", name: "Worktrees not in the list", detail: "Their projects are outside the folders you chose, or they are left over"),
            Spot(kind: .codex, path: home + "/.codex", name: "Other Codex files"),
            Spot(kind: .codex, path: support + "/Codex", name: "Files of the Codex app"),
            Spot(kind: .codex, path: home + "/.cache/codex-runtimes", name: "Programs Codex downloaded"),
            Spot(kind: .apps, path: "/Applications"), Spot(kind: .apps, path: home + "/Applications"),
            Spot(kind: .mac, path: "/Library", name: "Files for every user", detail: "The Library folder of this Mac"),
            Spot(kind: .mac, path: "/private/var", name: "Records and working files of macOS"),
            Spot(kind: .mac, path: "/opt", name: "Programs in /opt"), Spot(kind: .mac, path: "/usr/local", name: "Programs in /usr/local")]
        for n in names(lib + "/Caches") { out.append(Spot(kind: n.hasPrefix("com.anthropic.") ? .claude : n.hasPrefix("com.openai.codex") ? .codex : .caches, path: lib + "/Caches/" + n, name: n.hasPrefix("com.anthropic.") || n.hasPrefix("com.openai.codex") ? "Cache" : nil)) }
        for n in names(home + "/.cache") { out.append(Spot(kind: .caches, path: home + "/.cache/" + n, name: n == "huggingface" ? "Downloaded AI models" : nil, detail: n == "huggingface" ? "From Hugging Face, in ~/.cache" : "")) }
        if let cache { for n in names(cache) { out.append(Spot(kind: .caches, path: cache + "/" + n, detail: "Graphics and other working files")) } }
        for p in [temp, "/private/tmp", "/private/var/tmp"].compactMap({ $0 }) { out.append(Spot(kind: .temporary, path: p, name: p == temp ? "Of your apps" : p)) }
        for n in names(support) { out.append(Spot(kind: .appData, path: support + "/" + n)) }
        // Looking into these makes macOS ask about each one, so they wait until it allows everything.
        let closed: Set<String> = ["Containers", "Group Containers", "Mail", "Messages", "Mobile Documents", "CloudStorage", "Photos", "Safari", "Calendars", "Application Scripts", "Daemon Containers"]
        for n in names(lib) where n != "Caches" && n != "Application Support" && (full || !closed.contains(n)) { out.append(Spot(kind: .appData, path: lib + "/" + n)) }
        for n in names(home) where n != "Library" && n != "Applications" {
            if n == ".Trash" { if full { out.append(Spot(kind: .files, path: home + "/.Trash", name: "Trash", detail: "Empty it to get this back")) } }
            else if n == ".cache" { continue }
            else { out.append(Spot(kind: n.hasPrefix(".") ? .hidden : .files, path: home + "/" + n)) }
        }
        for f in folders where !f.hasPrefix(home + "/") { out.append(Spot(kind: .files, path: f)) }
        var seen = Set<String>()
        return out.filter { seen.insert($0.path).inserted && there($0.path) }
    }

    /// Places apps get a question or a refusal for. They stay out of the walk as well.
    static func guarded(home: String) -> Set<String> {
        var out: Set = [home + "/Music/Music", home + "/Movies/TV"]
        for f in ["Pictures", "Movies"] { for n in (try? FileManager.default.contentsOfDirectory(atPath: home + "/" + f)) ?? [] where n.hasSuffix("library") || n.hasSuffix(" Library") { out.insert(home + "/\(f)/\(n)") } }
        return out
    }

    /// "com.google.Chrome.helper" says little, "Google Chrome" does.
    static func readable(_ raw: String) -> String {
        guard raw.split(separator: ".").count >= 3, !raw.hasPrefix(".") else { return raw }
        var id = raw.split(separator: "+").last.map(String.init) ?? raw
        if id.split(separator: ".").count < 3 { return raw }
        while id.split(separator: ".").count >= 3 {
            if let u = NSWorkspace.shared.urlForApplication(withBundleIdentifier: id) { return FileManager.default.displayName(atPath: u.path).replacingOccurrences(of: ".app", with: "").replacingOccurrences(of: #" Helper.*$| \(.*\)$"#, with: "", options: .regularExpression) }
            id = id.split(separator: ".").dropLast().joined(separator: ".")
        }
        return raw
    }

    /// The largest ones by name, and the many small ones on one line.
    static func largest(_ all: [SpacePart], id: String, keep: Int = 8) -> [SpacePart] {
        let l = all.filter { $0.bytes > 0 }.sorted { ($0.bytes, $1.id) > ($1.bytes, $0.id) }
        let big = l.prefix(keep).filter { $0.bytes >= 50_000_000 }, rest = l.dropFirst(big.count)
        guard rest.count > 1 else { return l }
        return big + [SpacePart(id: id + "/…", name: "\(rest.count) smaller", bytes: rest.reduce(0) { $0 + $1.bytes })]
    }

    static func part(_ s: Spot, _ w: Walk) -> SpacePart {
        let kids = w.children.map { SpacePart(id: s.path + "/" + $0.key, name: readable($0.key), bytes: $0.value, path: s.path + "/" + $0.key) }
        // A folder with only small things in it has nothing more to say.
        let shown = w.bytes >= 300_000_000 && s.path != "/private/var" ? largest(kids, id: s.path, keep: 6) : []
        return SpacePart(id: s.path, name: s.name ?? readable((s.path as NSString).lastPathComponent), detail: s.detail, bytes: w.bytes, path: s.path, parts: shown.count > 1 || shown.first?.path != nil ? shown : [])
    }

    struct Volumes { var total, plainFree, softFree, data, system, preboot, swap: UInt64
        static func now() -> Volumes? {
            guard let v = try? URL(fileURLWithPath: "/").resourceValues(forKeys: [.volumeTotalCapacityKey, .volumeAvailableCapacityKey, .volumeAvailableCapacityForImportantUsageKey]), let t = v.volumeTotalCapacity, let f = v.volumeAvailableCapacity else { return nil }
            return Volumes(total: UInt64(t), plainFree: UInt64(max(0, f)), softFree: UInt64(max(0, v.volumeAvailableCapacityForImportantUsage ?? 0)), data: Space.used("/System/Volumes/Data"), system: Space.used("/"), preboot: Space.used("/System/Volumes/Preboot"), swap: Space.used("/System/Volumes/VM"))
        }
    }

    static func report(_ found: [(Spot, Walk)], trees: UInt64, volumes v: Volumes, full: Bool, at: Date = Date()) -> SpaceReport {
        var r = SpaceReport(); r.full = full; r.at = at
        let taken = v.total - min(v.total, v.plainFree), measured = found.reduce(0) { $0 + $1.1.bytes }
        r.whole = taken - min(taken, trees); r.clearable = v.softFree > v.plainFree ? v.softFree - v.plainFree : 0
        for k in Kind.allCases {
            var l = found.filter { $0.0.kind == k }.map { part($0.0, $0.1) }
            if k == .apps { l = found.filter { $0.0.kind == k }.flatMap { s, w in w.children.map { SpacePart(id: s.path + "/" + $0.key, name: $0.key.replacingOccurrences(of: ".app", with: ""), bytes: $0.value, path: s.path + "/" + $0.key) } } }
            if k == .mac {
                let outside = taken - min(taken, v.data), named = v.system + v.preboot + v.swap
                l += [SpacePart(id: "mac-system", name: "The system itself", bytes: v.system), SpacePart(id: "mac-preboot", name: "Starting up and updates", detail: "Grows while an update waits to be installed", bytes: v.preboot),
                      SpacePart(id: "mac-swap", name: "Memory moved to the disk", detail: "Smaller again after a restart", bytes: v.swap), SpacePart(id: "mac-rest", name: "Recovery and other parts", bytes: outside - min(outside, named))]
            }
            // One place under a heading would only say the same twice.
            let bytes = l.reduce(0) { $0 + $1.bytes }, (n, d) = title(k)
            if bytes >= 10_000_000 { r.parts.append(SpacePart(id: "kind-\(k.rawValue)", name: n, detail: d, bytes: bytes, parts: l.count == 1 && !l[0].parts.isEmpty ? l[0].parts : largest(l, id: "kind-\(k.rawValue)"))) }
        }
        r.parts.sort { $0.bytes > $1.bytes }
        let left = v.data - min(v.data, measured + trees)
        if left >= 100_000_000 { r.parts.append(SpacePart(id: "unseen", name: "Not visible to this app", detail: full ? "Snapshots macOS keeps, and files of the system" : "The Trash, photos, mail, messages, and snapshots macOS keeps", bytes: left)) }
        return r
    }

    /// macOS only opens the Trash to an app that was given Full Disk Access.
    static func seesAll(home: String = NSHomeDirectory()) -> Bool { (try? FileManager.default.contentsOfDirectory(atPath: home + "/.Trash")) != nil }
    static func folder(_ name: Int32) -> String? {
        var b = [CChar](repeating: 0, count: 1024); guard confstr(name, &b, b.count) > 0 else { return nil }
        let p = String(cString: b); return (p.hasPrefix("/var/") ? "/private" + p : p).trimmingCharacters(in: CharacterSet(charactersIn: "/")).withSlash
    }
}
private extension String { var withSlash: String { "/" + self } }

@MainActor final class SpaceModel: ObservableObject {
    @Published var report: SpaceReport?
    @Published var measuring = false
    @Published var done = 0.0
    /// Three at a time and at low priority, so that the Mac stays quick.
    private let work: OperationQueue = { let q = OperationQueue(); q.maxConcurrentOperationCount = 3; q.qualityOfService = .utility; return q }()

    func measure(folders: [String], trees: [Tree]) {
        guard !measuring else { return }
        measuring = true; done = 0
        let work = self.work
        DispatchQueue.global(qos: .utility).async {
            let home = NSHomeDirectory(), full = Space.seesAll()
            let spots = Space.spots(home: home, folders: folders, cache: Space.folder(_CS_DARWIN_USER_CACHE_DIR), temp: Space.folder(_CS_DARWIN_USER_TEMP_DIR), full: full)
            let skip = Set(spots.map(\.path)).union(trees.map(\.id)).union(full ? [] : Space.guarded(home: home))
            let lock = NSLock(); var found: [(Space.Spot, Space.Walk)] = []
            let all = BlockOperation {}
            for s in spots {
                let o = BlockOperation {
                    let w = Space.walk(s.path, skipping: skip)
                    lock.lock(); found.append((s, w)); let n = Double(found.count) / Double(spots.count); lock.unlock()
                    Task { @MainActor in self.done = max(self.done, n) }
                }
                all.addDependency(o); work.addOperation(o)
            }
            work.addOperation(all); all.waitUntilFinished()
            let r = Space.Volumes.now().map { Space.report(found, trees: trees.reduce(0) { $0 + ($1.bytes ?? 0) }, volumes: $0, full: full) }
            Task { @MainActor in self.report = r; self.measuring = false }
        }
    }
}

struct SpaceSheet: View {
    @ObservedObject var space: SpaceModel
    let again: () -> Void, close: () -> Void
    @State var open: Set<String> = []
    var forPicture = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 5) {
                    Text("What fills your disk").font(.title3.weight(.semibold))
                    if let r = space.report { Text("\(diskSize(r.whole)) besides the worktrees").foregroundStyle(.secondary) }
                    else { Text("Everything besides the worktrees").foregroundStyle(.secondary) }
                }
                Spacer()
                if let r = space.report, !space.measuring { Text("Measured \(r.at.formatted(date: .omitted, time: .shortened))").font(.callout).foregroundStyle(.secondary) }
            }.padding(20)
            Divider()
            if let r = space.report { if forPicture { list(r) } else { ScrollView { list(r) }.frame(maxHeight: .infinity) } }
            else { VStack(spacing: 10) { ProgressView(value: space.done).frame(width: 260); Text("Adding up sizes. This takes a moment.").foregroundStyle(.secondary); Text("If macOS asks about a folder, you can say no. It is then left out.").font(.callout).foregroundStyle(.secondary) }.frame(maxWidth: .infinity, maxHeight: .infinity) }
            Divider()
            VStack(alignment: .leading, spacing: 12) {
                if let r = space.report {
                    if r.clearable >= 1_000_000_000 { note("macOS can clear \(diskSize(r.clearable)) of this by itself, so the bar already counts it as free.") }
                    if !r.full { HStack(alignment: .firstTextBaseline) { note("To see the Trash and other closed places too, allow Full Disk Access for Tabs & Trees, then measure again."); Button("Open Settings") { if let u = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles") { NSWorkspace.shared.open(u) } }.fixedSize() } }
                }
                HStack {
                    note("Nothing is deleted from here.")
                    Spacer()
                    if space.measuring, space.report != nil { ProgressView(value: space.done).frame(width: 110) }
                    Button("Measure again", action: again).disabled(space.measuring)
                    Button("Done", action: close).keyboardShortcut(.defaultAction)
                }
            }.padding(20)
        }.frame(width: 640, height: forPicture ? nil : 620)
    }
    private func note(_ t: String) -> some View { Text(t).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true) }

    private struct Line: Identifiable { let part: SpacePart, depth: Int; var id: String { part.id } }
    private func lines(_ l: [SpacePart], _ depth: Int = 0) -> [Line] { l.flatMap { p in [Line(part: p, depth: depth)] + (open.contains(p.id) ? lines(p.parts, depth + 1) : []) } }
    private func list(_ r: SpaceReport) -> some View {
        let top = max(r.parts.map(\.bytes).max() ?? 1, 1)
        return VStack(alignment: .leading, spacing: 11) { ForEach(lines(r.parts)) { row($0.part, $0.depth, top) } }.padding(20)
    }
    private func row(_ p: SpacePart, _ depth: Int, _ top: UInt64) -> some View {
        HStack(spacing: 10) {
            Button { if open.remove(p.id) == nil { open.insert(p.id) } } label: {
                HStack(spacing: 8) {
                    Image(systemName: "chevron.right").font(.caption.weight(.semibold)).rotationEffect(.degrees(open.contains(p.id) ? 90 : 0)).foregroundStyle(.secondary).opacity(p.parts.isEmpty ? 0 : 1).frame(width: 12)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(p.name).fontWeight(depth == 0 ? .medium : .regular).lineLimit(1).truncationMode(.middle)
                        if !p.detail.isEmpty { Text(p.detail).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true) }
                    }
                    Spacer(minLength: 8)
                }.contentShape(Rectangle())
            }.buttonStyle(.plain).allowsHitTesting(!p.parts.isEmpty).accessibilityValue(p.parts.isEmpty ? "" : open.contains(p.id) ? "Open" : "Closed")
            ZStack(alignment: .leading) {
                RoundedRectangle(cornerRadius: 3).fill(Color.secondary.opacity(0.12))
                RoundedRectangle(cornerRadius: 3).fill(Color.chartGray).opacity(depth == 0 ? 1 : 0.65).frame(width: max(2, 130 * Double(min(p.bytes, top)) / Double(top)))
            }.frame(width: 130, height: 8).accessibilityHidden(true)
            Text(diskSize(p.bytes)).monospacedDigit().fontWeight(depth == 0 ? .medium : .regular).frame(width: 66, alignment: .trailing)
            ZStack {
                if let path = p.path { Button { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)]) } label: { Image(systemName: "folder") }.buttonStyle(.borderless).help("Show \((path as NSString).abbreviatingWithTildeInPath) in the Finder").accessibilityLabel("Show \(p.name) in the Finder") }
            }.frame(width: 22)
        }.padding(.leading, CGFloat(depth) * 20)
    }
}
