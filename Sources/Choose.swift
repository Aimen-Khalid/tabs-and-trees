import SwiftUI

/// One thing that can be turned off, wherever it is listed.
struct Thing: Identifiable {
    enum What { case item(Item), engine(Group), outside(Outside) }
    let id: String
    let what: What
    let name: String, detail: String, icon: String
    let memory: UInt64
    var caution: String?              // said beside it before it is turned off
    var kept = false                  // the person pinned it
}

/// The things of one section: a session, what no session claims, or what is outside Claude and Codex.
struct Bunch: Identifiable {
    let id: String, title: String
    var group: Group?
    var things: [Thing]
}

enum Choose {
    static func engineID(_ g: Group) -> String { "engine-" + g.id }

    static func thing(_ i: Item, _ g: Group, pins: Set<String>) -> Thing {
        let kept = pins.contains(Policy.pinKey(i, g))
        let why = i.leftover ? nil : kept ? "You chose to keep this" : i.connected > 0 || i.needed ? "In use by a page or another session" : i.kind == .tab ? "Anything typed into the page is lost" : i.guess && g.state != .unknown ? "Best guess that it belongs here" : nil
        return Thing(id: i.id, what: .item(i), name: i.title, detail: [i.kind == .tab ? "Browser tab" : i.kind == .chrome ? "Hidden browser" : "Server", i.detail.isEmpty ? nil : i.detail].compactMap { $0 }.joined(separator: ", "),
                     icon: i.kind == .tab ? "macwindow" : i.kind == .chrome ? "eye.slash" : "server.rack", memory: i.memory, caution: why, kept: kept)
    }
    static func thing(_ o: Outside, codex: Bool = false) -> Thing {
        Thing(id: o.id, what: .outside(o), name: o.name, detail: o.detail, icon: o.kind == .app ? "app.dashed" : "terminal", memory: o.memory,
              caution: codex ? "Closes all Codex sessions. Conversations are kept" : o.kind == .app ? "Can ask you to save first" : "Whatever uses it stops, and it may lose unsaved work")
    }
    /// The program behind a session. Its conversation is always kept.
    static func engine(_ g: Group) -> Thing? {
        guard g.state != .unknown, !g.engine.isEmpty else { return nil }
        return Thing(id: engineID(g), what: .engine(g), name: g.shared ? "Commands it runs" : "The session itself", detail: g.shared ? "The Codex app stays open" : "The conversation is kept", icon: "bubble.left", memory: g.otherMemory,
                     caution: g.state == .working ? "It stops in the middle of its work" : g.shared ? nil : "Timers and repeating tasks set in it stop")
    }

    /// Everything on the page that has an off button, section by section.
    static func bunches(_ s: Snapshot, who: Who, outside: Bool, pins: Set<String>) -> [Bunch] {
        var out = s.groups(who).map { g in Bunch(id: g.id, title: g.title, group: g, things: g.items.map { thing($0, g, pins: pins) } + [engine(g)].compactMap { $0 }) }
        if who != .claude, let c = s.codex.asApp { out.append(Bunch(id: "codex-app", title: "Codex app", things: [thing(c, codex: true)])) }
        if outside { out.append(Bunch(id: "outside", title: s.hasCodex ? "Outside Claude and Codex" : "Outside Claude", things: s.outside.filter(\.canQuit).sorted { $0.memory > $1.memory }.map { thing($0) })) }
        return out.filter { !$0.things.isEmpty }
    }
    /// Only the chosen ones, in the same sections.
    static func only(_ l: [Bunch], _ ids: Set<String>) -> [Bunch] { l.compactMap { b in var b = b; b.things.removeAll { !ids.contains($0.id) }; return b.things.isEmpty ? nil : b } }

    /// What may still be turned off once the question was answered: it must still run, and its session must not have started working meanwhile.
    static func still(_ chosen: [Thing], asked: Snapshot, now: Snapshot) -> (go: [Thing], left: [String]) {
        func working(_ s: Snapshot) -> Set<String> { Set(s.groups.filter { $0.state == .working }.map(\.id)) }
        let new = working(now).subtracting(working(asked))
        var go: [Thing] = [], left: [String] = []
        for t in chosen {
            switch t.what {
            case .item(let old):
                guard let g = now.groups.first(where: { $0.items.contains { $0.id == old.id } }), let i = g.items.first(where: { $0.id == old.id }) else { continue }
                if new.contains(g.id) { left.append(g.title) } else { go.append(Thing(id: t.id, what: .item(i), name: t.name, detail: t.detail, icon: t.icon, memory: i.memory)) }
            case .engine(let old):
                guard let g = now.groups.first(where: { $0.id == old.id }), !g.engine.isEmpty else { continue }
                if new.contains(g.id) { left.append(g.title) } else { go.append(Thing(id: t.id, what: .engine(g), name: t.name, detail: t.detail, icon: t.icon, memory: g.otherMemory)) }
            case .outside(let old):
                if (old.id == "codex-app" ? now.codex.asApp : now.outside.first { $0.id == old.id })?.canQuit == true { go.append(t) }
            }
        }
        return (go, Array(Set(left)).sorted())
    }

    /// True when it is gone. An app is only asked, so it can stay open to save something.
    static func off(_ t: Thing) async -> Bool {
        switch t.what {
        case .item(let i): return await Scanner.turnOff(i)
        case .engine(var g): g.items = []; return await Scanner.end(g)
        case .outside(let o): return await Others.quit(o)
        }
    }
}

/// A checkbox for one row, or for a whole section, where it can be half filled.
struct Tick: View {
    enum State { case off, some, on }
    let state: State, label: String
    let flip: () -> Void
    static func of(_ ids: [String], _ chosen: Set<String>) -> State { let n = ids.filter(chosen.contains).count; return n == 0 ? .off : n == ids.count ? .on : .some }
    var body: some View {
        Button(action: flip) {
            Image(systemName: state == .on ? "checkmark.square.fill" : state == .some ? "minus.square.fill" : "square").font(.system(size: 16)).foregroundStyle(state == .off ? Color.secondary : Color.accentColor).frame(width: 22, height: 22).contentShape(Rectangle())
        }.buttonStyle(.plain).accessibilityLabel(label).accessibilityValue(state == .on ? "Selected" : state == .some ? "Partly selected" : "Not selected").accessibilityAddTraits(.isToggle)
    }
}

/// The question before several things are turned off. Anything can still be unticked here.
struct OffSheet: View {
    let title: String
    let bunches: [Bunch]
    var color: (Group) -> Color = { _ in .gray }
    @State var on: Set<String>
    let turnOff: ([Thing]) -> Void, cancel: () -> Void
    var forPicture = false
    private var chosen: [Thing] { bunches.flatMap(\.things).filter { on.contains($0.id) } }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 5) {
                Text(title).font(.title3.weight(.semibold))
                Text(chosen.isEmpty ? "Nothing is selected." : "\(chosen.count) selected, using about \(size(chosen.reduce(0) { $0 + $1.memory })). Untick anything you want to leave on.").foregroundStyle(.secondary)
            }.padding(20)
            Divider()
            if forPicture { list } else { ScrollView { list }.frame(maxHeight: 400) }
            Divider()
            HStack { Spacer(); Button("Cancel", role: .cancel, action: cancel).keyboardShortcut(.cancelAction); Button(chosen.isEmpty ? "Turn off" : "Turn off \(chosen.count)") { turnOff(chosen) }.keyboardShortcut(.defaultAction).disabled(chosen.isEmpty) }.padding(20)
        }.frame(width: 560)
    }
    private func flip(_ ids: [String]) { if Tick.of(ids, on) == .on { on.subtract(ids) } else { on.formUnion(ids) } }
    private var list: some View {
        VStack(alignment: .leading, spacing: 18) {
            ForEach(bunches) { b in
                VStack(alignment: .leading, spacing: 9) {
                    HStack(spacing: 8) {
                        if b.things.count > 1 { Tick(state: Tick.of(b.things.map(\.id), on), label: "All of \(b.title)") { flip(b.things.map(\.id)) } }
                        if let g = b.group { Circle().fill(color(g)).frame(width: 9, height: 9).accessibilityHidden(true) }
                        Text(b.title).font(.headline).lineLimit(1)
                        if let g = b.group, g.state != .unknown { Text(g.state.rawValue).font(.callout).foregroundStyle(g.state == .working ? Color.orange : .secondary).fixedSize() }
                        Spacer(minLength: 0)
                    }
                    ForEach(b.things) { t in
                        HStack(spacing: 10) {
                            Tick(state: on.contains(t.id) ? .on : .off, label: t.name) { flip([t.id]) }
                            Image(systemName: t.icon).frame(width: 20).foregroundStyle(.secondary).accessibilityHidden(true)
                            VStack(alignment: .leading, spacing: 1) {
                                Text(t.name).lineLimit(1).truncationMode(.middle)
                                Text(t.detail).font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                                if let c = t.caution { Text(c).font(.caption).foregroundStyle(t.kept || c.hasPrefix("In use") || c.hasPrefix("It stops") ? Color.orange : .secondary) }
                            }
                            Spacer(minLength: 8)
                            Text(size(t.memory)).monospacedDigit().fixedSize()
                        }
                    }
                }
            }
        }.padding(20).frame(maxWidth: .infinity, alignment: .leading)
    }
}
