import AppKit
import RaymarchCore

extension AppDelegate {
    /// Something the apps mode lists: an app or a built-in command.
    enum Hit {
        case app(AppEntry)
        case command(Command)
    }

    /// Everything the apps mode searches, prepared once per change to the apps or the config rather
    /// than on every keystroke: the hits, their usage keys and a search index over their names.
    struct Catalog {
        let hits: [Hit]
        /// Usage keys, "app:<path>" or "command:<id>".
        let keys: [String]
        let indexByKey: [String: Int]
        /// The name shown for each hit, which the index searches.
        let names: [String]
        let index: SearchIndex
        /// [aliases] of each hit, and the hit each lowercased alias belongs to.
        let aliases: [[String]]
        let aliasIndex: [String: Int]
        /// Usage bonus per hit, and the order of the list with nothing typed. Usage decays over days,
        /// so these are worked out again only after a launch or once they are a minute old.
        var boosts: [Int] = []
        var unfiltered: [Int] = []
        var rankedAt = Date.distantPast
        /// The row for each hit, made the first time it is shown and kept until the catalog is rebuilt.
        let rows = Rows()

        final class Rows {
            var made: [Int: PanelItem] = [:]
        }
    }

    func catalog(at now: Date) -> Catalog {
        var c = catalogStore ?? {
            // Buried apps and commands ([buried]) are left out; raymarch:dredge lists them.
            let buriedApps = Set(config.buriedApps.map { $0.lowercased() }), buriedCommands = Set(config.buriedCommands)
            let hits = commands.filter { !buriedCommands.contains($0.id) }.map(Hit.command)
                + apps.filter { !buriedApps.contains($0.name.lowercased()) }.map(Hit.app)
            let names = hits.map { switch $0 { case .app(let a): a.name; case .command(let c): c.title } }
            let appAliases = Swift.Dictionary(config.appAliases.map { ($0.key.lowercased(), $0.value) }, uniquingKeysWith: +)
            let aliases = hits.map { hit -> [String] in
                switch hit {
                case .app(let a): appAliases[a.name.lowercased()] ?? []
                case .command(let c): config.commandAliases[c.id] ?? []
                }
            }
            var aliasIndex: [String: Int] = [:]
            for (i, list) in aliases.enumerated() { for a in list where aliasIndex[a.lowercased()] == nil { aliasIndex[a.lowercased()] = i } }
            let searchNames = zip(zip(hits, names), aliases).map { pair, aliases -> String in
                let (hit, name) = pair
                guard case .command(let command) = hit, command.id.hasPrefix(ScriptCommand.prefix) else {
                    return ItemAliases.searchName(name, aliases)
                }
                return ItemAliases.searchName(name + " " + command.id, aliases)
            }
            let keys = hits.map { switch $0 { case .app(let a): "app:" + a.path; case .command(let c): "command:" + c.id } }
            let indexByKey = Swift.Dictionary(keys.enumerated().map { ($1, $0) }, uniquingKeysWith: { first, _ in first })
            return Catalog(hits: hits, keys: keys, indexByKey: indexByKey,
                           names: names, index: SearchIndex(names: searchNames), aliases: aliases, aliasIndex: aliasIndex)
        }()
        if now.timeIntervalSince(c.rankedAt) > 60 || now < c.rankedAt {
            let ranked = config.search.rankByUsage
            c.boosts = ranked ? c.keys.map { usage.boost($0, at: now) } : []
            c.unfiltered = ranked ? usage.sorted(Array(c.hits.indices), at: now) { c.keys[$0] } : Array(c.hits.indices)
            c.rankedAt = now
            catalogStore = c
        }
        return c
    }

    /// Whether a query is only whitespace. Any visible ASCII character settles it without trimming.
    static func isBlank(_ q: String) -> Bool {
        if q.utf8.contains(where: { $0 > 0x20 && $0 < 0x7F }) { return false }
        return q.trimmingCharacters(in: .whitespaces).isEmpty
    }

    func switchSearchScope(_ scope: SearchScope) {
        guard panel.mode.name != scope.modeName else { return }
        let mode: PanelMode
        switch scope {
        case .all: mode = appsMode
        case .agents:
            let providers = activeExtensions.compactMap { $0 as? AgentSearchProvider }
            mode = PanelMode(name: scope.modeName, placeholder: "Search agents…") { [unowned self] query in
                let lists = providers.map { $0.searchAgents(query) }
                var items: [PanelItem] = []
                var ids: [String] = []
                for list in lists {
                    for i in 0..<list.count where list[i].isAgent {
                        items.append(list[i])
                        ids.append(list.selectionIDs?[i] ?? list[i].title)
                    }
                }
                for match in windowAgents.matches(query) {
                    if match.row.title.caseInsensitiveCompare(query) == .orderedSame {
                        items.insert(match.row, at: 0)
                        ids.insert(match.id, at: 0)
                    } else {
                        items.append(match.row)
                        ids.append(match.id)
                    }
                }
                var groups: [(start: Int, title: String)] = []
                if !items.isEmpty { groups.append((0, "Active Agents")) }
                let recent = windowAgents.recentCodexChats(query)
                if !recent.isEmpty {
                    groups.append((items.count, "Recent Codex Chats"))
                    items.append(contentsOf: recent.map(\.row))
                    ids.append(contentsOf: recent.map(\.id))
                }
                if items.isEmpty {
                    if let pending = lists.first(where: { $0.first?.busy == true }) { return pending }
                    return PanelResults([PanelItem(title: "No matching agents", iconPath: nil, symbol: "moon.zzz", keepsOpen: true) {}])
                }
                return PanelResults(count: items.count, selectionIDs: ids, groups: groups) { items[$0] }
            } onClose: { [unowned self] in switchSearchScope(.all) }
        case .files:
            guard let files = activeExtensions.compactMap({ $0 as? FilesExtension }).first else {
                panel.showStatus("File search is disabled")
                return
            }
            mode = files.fileMode
        case .applications, .commands: mode = catalogMode(scope)
        }
        panel.present(mode, query: panel.query, selectQuery: false)
    }

    private func catalogMode(_ scope: SearchScope) -> PanelMode {
        PanelMode(name: scope.modeName, placeholder: "Search " + scope.title.lowercased() + "…") { [unowned self] query in
            let catalog = catalog(at: Date())
            let ranked = Self.isBlank(query) ? catalog.unfiltered : catalog.index.rank(query, boost: catalog.boosts)
            var hits = ranked.filter { index in
                switch catalog.hits[index] {
                case .app: scope == .applications
                case .command: scope == .commands
                }
            }
            let alias = query.trimmingCharacters(in: .whitespaces).lowercased()
            if !alias.isEmpty, let exact = hits.firstIndex(where: { catalog.aliases[$0].contains { $0.lowercased() == alias } }) {
                let hit = hits.remove(at: exact)
                hits.insert(hit, at: 0)
            }
            return PanelResults(count: hits.count) { [unowned self] in row(catalog, hits[$0]) }
        } onClose: { [unowned self] in switchSearchScope(.all) }
    }

    var appsMode: PanelMode {
        PanelMode(name: "apps", placeholder: config.appearance.placeholder) { [unowned self] q in
            let catalog = catalog(at: Date())
            let blank = Self.isBlank(q)
            var found = blank ? (config.search.expanded ? catalog.unfiltered : []) : catalog.index.rank(q, boost: catalog.boosts)
            // The item with exactly the typed alias is first, so Enter opens it.
            if !blank, let hit = catalog.aliasIndex[q.trimmingCharacters(in: .whitespaces).lowercased()] {
                found.removeAll { $0 == hit }
                found.insert(hit, at: 0)
            }
            rootFound = found
            rootExtra = []
            let leadingRows = activeExtensions.flatMap { $0.lead(for: q) }
            let desktop = AgentRows.hidden ? [] : windowAgents.matches(q).map(\.row)
            let desktopLast = !blank && AgentRows.typedLast
            let leadingAgents = leadingRows.filter(\.isAgent)
            let firstAgents = desktopLast ? leadingAgents :
                desktop.filter { $0.title.caseInsensitiveCompare(q) == .orderedSame } + leadingAgents
                + desktop.filter { $0.title.caseInsensitiveCompare(q) != .orderedSame }
            var lead = leadingRows.filter { !$0.isAgent }
            let useAliases = config.search.linkAliases
            // "alias address" gives the address an alias when it is saved.
            let aliased = lead.isEmpty && useAliases ? SavedLinks.aliased(from: q) : nil
            let typed = lead.isEmpty ? aliased?.url ?? WebAddress.url(from: q) : nil
            var first = typed?.absoluteString
            if let typed { lead = [urlItem(typed, alias: aliased?.alias)] }
            // The link with exactly the typed alias is first, so Enter opens it.
            else if lead.isEmpty, useAliases, let link = links.link(aliased: q), let url = URL(string: link) {
                lead = [urlItem(url, saved: true)]
                first = link
            }
            // Saved links matching the text come after the apps and commands; the typed address is already first.
            let saved = blank ? [] : links.matching(q, aliases: useAliases).filter { $0 != first }.compactMap { link in
                URL(string: link).map { urlItem($0, saved: true) }
            }
            let lastRows = blank ? [] : activeExtensions.flatMap { $0.last(for: q) }
            let lastAgents = lastRows.filter(\.isAgent) + (desktopLast ? desktop : [])
            let trail = blank ? [] : saved + activeExtensions.flatMap { $0.trail(for: q) }
                + lastRows.filter { !$0.isAgent } + fallbackRows(catalog, typed: q, except: found)
            let suggestionCount = lead.count + found.count + trail.count
            var groups: [(start: Int, title: String)] = []
            if !firstAgents.isEmpty { groups.append((0, "Active Agents")) }
            if suggestionCount > 0 && (!firstAgents.isEmpty || !lastAgents.isEmpty) {
                groups.append((firstAgents.count, "Suggestions"))
            }
            if !lastAgents.isEmpty { groups.append((firstAgents.count + suggestionCount, "Active Agents")) }
            return PanelResults(count: firstAgents.count + suggestionCount + lastAgents.count, groups: groups) { [unowned self] index in
                if index < firstAgents.count { return firstAgents[index] }
                let i = index - firstAgents.count
                if i >= suggestionCount { return lastAgents[i - suggestionCount] }
                if i < lead.count { return lead[i] }
                if i >= lead.count + found.count { return trail[i - lead.count - found.count] }
                let hit = found[i - lead.count]
                return row(catalog, hit)
            }
        }
    }

    /// search.fallbacks: the rows of its commands, for the end of the list. A command already in `found`
    /// (the text matches it) has its row there, so it gets none here.
    private func fallbackRows(_ catalog: Catalog, typed: String, except found: [Int]) -> [PanelItem] {
        var seen = Set<Int>()
        let text = typed.trimmingCharacters(in: .whitespacesAndNewlines)
        return config.search.fallbacks.compactMap { id in
            guard let hit = catalog.indexByKey["command:" + id], seen.insert(hit).inserted,
                  !found.contains(hit), !rootExtra.contains(hit) else { return nil }
            return item(for: catalog.hits[hit], key: catalog.keys[hit], typed: text)
        }
    }

    /// The row of a catalog hit, kept until the catalog is rebuilt. A command whose symbol shows its
    /// state gets a new row each time, so the symbol is current.
    private func row(_ catalog: Catalog, _ hit: Int) -> PanelItem {
        if let row = catalog.rows.made[hit] { return row }
        let row = item(for: catalog.hits[hit], key: catalog.keys[hit])
        if case .command(let c) = catalog.hits[hit], c.stateSymbol != nil || c.stateTitle != nil { return row }
        catalog.rows.made[hit] = row
        return row
    }

    /// ExtensionHost.catalogRows.
    func catalogRows(_ keys: [String], limit: Int) -> [PanelItem] {
        guard limit > 0, !keys.isEmpty else { return [] }
        let catalog = catalog(at: Date())
        var rows: [PanelItem] = []
        for key in keys where rows.count < limit {
            guard let hit = catalog.indexByKey[key], !rootFound.contains(hit), rootExtra.insert(hit).inserted else { continue }
            rows.append(row(catalog, hit))
        }
        return rows
    }

    /// Where the app that defines suggested shortcuts from `source` is installed, looked up once.
    private func badgePath(_ source: ShortcutSource) -> String? {
        guard let id = source.appBundleID else { return nil }
        if let hit = badgePaths[id] { return hit }
        let path = NSWorkspace.shared.urlForApplication(withBundleIdentifier: id)?.path
        badgePaths[id] = path
        return path
    }

    /// The row for an app or a command; `key` is what a launch is counted under. With `typed` (a fallback
    /// row), a command that takes text gets that text, and closes the launcher itself if it should.
    private func item(for hit: Hit, key: String, typed: String? = nil) -> PanelItem {
        switch hit {
        case .app(let entry):
            var row = PanelItem(title: entry.name, iconPath: entry.path, kind: .application,
                             shortcut: hotkey(for: .app(entry.name))?.symbols ?? appShortcuts[entry.path]?.keys,
                             // A suggested shortcut is marked with the icon of the app that defines it.
                             shortcutBadge: hotkey(for: .app(entry.name)) == nil ? appShortcuts[entry.path].flatMap { badgePath($0.source) } : nil,
                             hotkeyTarget: .app(entry.name), restoresFocus: false,
                             quit: { Self.control(entry, $0) },
                             isRunning: { RunningApps.shared.isRunning(entry.path) }) { [unowned self] in
                NSWorkspace.shared.openApplication(at: URL(fileURLWithPath: entry.path),
                                                   configuration: NSWorkspace.OpenConfiguration())
                recordLaunch(key)
            }
            row.launchTitle = "Open Application"
            row.setAlias = { [unowned self] in presentAliasMode(.app(entry.name)) }
            row.bury = { [unowned self] in bury(.app(entry.name)) }
            row.aliases = aliases(for: .app(entry.name))
            if uninstallOn, UninstallExtension.offers(entry.path) {
                row.uninstall = { [unowned self] in uninstaller.review(path: entry.path, name: entry.name) }
            }
            return row
        case .command(let c):
            let title = c.stateTitle?() ?? c.title
            let parts = title.split(separator: ":", maxSplits: 1)
            let scope = parts.first == "spotter" ? "raymarch" : String(parts.first ?? "")
            let qualified = parts.count == 2 && c.id.hasPrefix(scope + ":")
            let displayTitle = qualified ? parts[1].replacingOccurrences(of: "_", with: " ").localizedCapitalized : title
            var row = PanelItem(title: displayTitle, iconPath: nil,
                             sourceLabel: qualified ? String(parts[0]).localizedCapitalized : "",
                             symbol: c.stateSymbol?() ?? config.commandSymbols[c.id] ?? c.defaultSymbol ?? "?",
                             image: c.stateSymbol?() == nil && config.commandSymbols[c.id] == nil ? c.image : nil,
                             kind: .command,
                             shortcut: (hotkey(for: .command(c.id)) ?? config.launcherHotkeys[c.id])?.symbols,
                             hotkeyTarget: .command(c.id),
                             keepsOpen: c.keepsOpen || (typed != nil && c.withText != nil)) { [unowned self] in
                recordLaunch(key)
                if let typed, let withText = c.withText { withText(typed) } else { c.run() }
            }
            row.launchTitle = "Run Command"
            row.disable = { [unowned self] in disableCommand(c.id) }
            row.bury = { [unowned self] in bury(.command(c.id)) }
            row.setAlias = { [unowned self] in presentAliasMode(.command(c.id)) }
            row.aliases = aliases(for: .command(c.id))
            return row
        }
    }

    /// A typed web address, or a saved link; choosing it opens the address in the default browser.
    /// The save_link keybind saves a typed address and removes a saved one; with `alias` (typed before
    /// the address) it saves the address with that alias, or gives a saved one the alias.
    private func urlItem(_ url: URL, saved: Bool = false, alias: String? = nil) -> PanelItem {
        let link = url.absoluteString
        let shown = alias ?? (config.search.linkAliases ? links.aliases[link] : nil)
        var item = PanelItem(title: shown.map { $0 + " — " + link } ?? link, iconPath: nil,
                             symbol: saved ? config.commandSymbols["link"] ?? "link" : config.commandSymbols["url"] ?? "globe",
                             kind: saved ? .link : .url, restoresFocus: false) {
            NSWorkspace.shared.open(url)
        }
        let known = links.contains(link)
        let remove = known && alias == nil
        let favicons = config.search.linkFavicons
        if known, favicons { item.image = linkIcons.image(for: link) }
        item.saveLink = (remove ? "Remove Link" : known ? "Set Alias" : "Save Link", { [unowned self] in
            if remove { links.remove(link) } else { links.add(link, alias: alias) }
            do { try links.save(to: SavedLinks.storeURL) } catch {
                NSLog("raymarch: could not save links: \(error)")
                return "Could not save links"
            }
            if favicons {
                if remove { linkIcons.forget(link, remaining: links.entries) } else if linkIcons.image(for: link) == nil { linkIcons.fetch(link) }
            }
            return (remove ? "Removed " : "Saved ") + (alias.map { $0 + " — " } ?? "") + link
        })
        if known, config.search.linkAliases {
            item.setAlias = { [unowned self] in panel.present(aliasMode(link)) }
        }
        return item
    }

    /// Takes an alias for a saved link: Enter on the typed text sets it, and the root search opens with
    /// the alias typed, the link first. With nothing typed, Enter removes the alias the link has.
    private func aliasMode(_ link: String) -> PanelMode {
        PanelMode(name: "link-alias", placeholder: "alias for \(link)") { [unowned self] q in
            let alias = q.trimmingCharacters(in: .whitespaces)
            let current = links.aliases[link]
            if !alias.isEmpty { return PanelResults([aliasRow("Set alias: \(alias)", "checkmark", link, alias)]) }
            if let current { return PanelResults([aliasRow("Remove alias: \(current)", "xmark", link, nil)]) }
            return PanelResults([PanelItem(title: "Type an alias for \(link)", iconPath: nil, symbol: "link", keepsOpen: true) {}])
        } onClose: { [unowned self] in
            panel.present(appsMode)
        }
    }

    /// A row in the alias view: Enter sets or removes the link's alias and goes back to the root search.
    private func aliasRow(_ title: String, _ symbol: String, _ link: String, _ new: String?) -> PanelItem {
        PanelItem(title: title, iconPath: nil, symbol: symbol, kind: .link, keepsOpen: true) { [unowned self] in
            links.setAlias(new, for: link)
            do { try links.save(to: SavedLinks.storeURL) } catch {
                NSLog("raymarch: could not save links: \(error)")
            }
            panel.present(appsMode, query: new ?? SavedLinks.name(link))
        }
    }
}
