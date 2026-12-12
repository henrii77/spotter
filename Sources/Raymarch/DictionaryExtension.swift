import AppKit
import RaymarchCore

/// dictionary:search looks up what you type (or the selected word) in the macOS dictionaries. The list
/// has the definitions, then the synonyms from a thesaurus, then the origin, each with its part of
/// speech at the right; the pane beside it has the whole text of the selected one, with its examples.
/// Choosing a row copies its text.
///
/// dictionary:reverse (reverse = true) goes the other way: it finds the words for a meaning you type,
/// with the vectors of an embedding model (WordIndex, WordIndexer). Choosing a word copies it.
@MainActor
final class DictionaryExtension: LauncherExtension {
    static let id = "dictionary"
    private static let reverseName = "dictionary-reverse"
    private let host: ExtensionHost
    private let dictionary = Dictionary()
    private var definitions = "", thesaurus = "", placeholder = ""
    private var useTyped = true
    private var keepOpen = true
    /// Whether the launcher is open, so the selected word is only copied out of another app.
    private let launcherVisible: () -> Bool

    private var reverse = false
    private var reversePlaceholder = ""
    private var limit = 30
    private var settings = WordIndexer.Settings()
    private var index: WordIndex?
    /// Reads the index from disk, and makes it when there is none and `wanted`.
    private var preparing: Task<Void, Never>?
    /// dictionary:reverse was opened: an index that is missing is made. Not before, because it takes minutes.
    private var wanted = false
    private var progress = ""
    private var failure: String?
    /// The closest words for each typed text, until the index or the settings change.
    private var answers: [String: [(word: String, score: Float)]] = [:]
    private var asking: (text: String, task: Task<Void, Never>)?
    /// The words of the last answer, shown while the next one is on its way, so the rows do not flicker.
    private var last: [(word: String, score: Float)] = []

    init(host: ExtensionHost, launcherVisible: @escaping () -> Bool) {
        self.host = host
        self.launcherVisible = launcherVisible
    }

    func apply(_ s: ExtensionSettings) throws {
        definitions = try s.string("definitions")
        thesaurus = try s.string("thesaurus")
        placeholder = try s.string("placeholder")
        useTyped = try s.bool("use_typed")
        keepOpen = try s.bool("keep_open")
        reversePlaceholder = try s.string("reverse_placeholder")
        limit = max(1, try s.int("reverse_limit"))
        let before = settings
        let on = try s.bool("reverse")
        if on { settings = try WordIndexer.Settings(s) }
        reverse = on
        answers = [:]
        if !on || settings != before { stopReverse() }
        if on, index == nil, preparing == nil, failure == nil { prepare() }
    }

    func disable() {
        reverse = false
        stopReverse()
    }

    func panelDidClose() { last = [] }

    var commands: [Command] {
        var list = [Command(id: "search", title: "search",
                            withText: useTyped ? { [unowned self] in host.show(searchMode, $0) } : nil) { [unowned self] in
            if AXIsProcessTrusted() {
                host.present(searchMode, SelectedText.word(allowCopy: !launcherVisible()))
            } else {
                host.present(searchMode, "")
                if launcherVisible() { _ = PermissionSession.shared.accessibility() }
            }
        }]
        if reverse {
            list.append(Command(id: "reverse", title: "reverse",
                                withText: useTyped ? { [unowned self] in host.show(reverseMode, $0) } : nil) { [unowned self] in
                host.present(reverseMode, "")
            })
        }
        return list
    }

    // MARK: Search

    var searchMode: PanelMode {
        PanelMode(name: "dictionary", placeholder: placeholder, search: { [unowned self] q in
            let word = q.trimmingCharacters(in: .whitespacesAndNewlines)
            return word.isEmpty ? .empty : PanelResults(rows(for: word))
        }, onClose: { [unowned self] in
            host.root("")
        }, showsDetail: true, staysOpen: keepOpen)
    }

    private func copy(_ text: String) -> () -> Void {
        { NSPasteboard.general.clearContents(); NSPasteboard.general.setString(text, forType: .string) }
    }

    /// The whole entry as text: the definitions under their parts of speech, then the origin.
    private func outline(_ entry: Dictionary.Entry) -> String {
        var text = DictionaryText.outline(entry.senses)
        if let origin = entry.origin { text += (text.isEmpty ? "" : "\n\n") + "origin\n" + origin }
        return text
    }

    /// A row for each definition, list of synonyms and the origin. The part of speech is not in the
    /// title: it is short at the right ("adj."), and in full in the pane.
    private func rows(for word: String) -> [PanelItem] {
        let entry = dictionary.entry(word, definitions: definitions, thesaurus: thesaurus)
        func row(_ text: String, label: String, id: String, preview: String, kind: String, partOfSpeech: String?) -> PanelItem {
            var info: [(label: String, value: String, iconPath: String?)] = [("Word", word, nil)]
            if let partOfSpeech { info.append(("Part of speech", partOfSpeech, nil)) }
            info.append(("Kind", kind, nil))
            return PanelItem(title: text, iconPath: nil, kind: ItemKind(label: label),
                             detail: { PanelDetail(id: word + "\u{1}" + id, preview: .text(preview), wrapsWords: true, information: info) },
                             action: copy(text))
        }
        var items: [PanelItem] = []
        for (i, s) in entry.senses.enumerated() {
            let examples = s.examples.map { "“\($0)”" }.joined(separator: "\n")
            items.append(row(s.text, label: DictionaryText.label(s.partOfSpeech) ?? "def.", id: "d\(i)",
                             preview: examples.isEmpty ? s.text : s.text + "\n\n" + examples, kind: "Definition", partOfSpeech: s.partOfSpeech))
        }
        for (i, s) in entry.synonyms.enumerated() {
            items.append(row(s.text, label: "syn.", id: "s\(i)", preview: s.text, kind: "Synonyms", partOfSpeech: s.partOfSpeech))
        }
        if let origin = entry.origin {
            items.append(row(origin, label: "orig.", id: "o", preview: origin, kind: "Origin", partOfSpeech: nil))
        }
        return items
    }

    // MARK: Reverse

    var reverseMode: PanelMode {
        PanelMode(name: Self.reverseName, placeholder: reversePlaceholder, search: { [unowned self] q in
            reverseRows(q)
        }, onClose: { [unowned self] in
            host.root("")
        }, showsDetail: true, staysOpen: keepOpen)
    }

    private func stopReverse() {
        preparing?.cancel()
        preparing = nil
        asking?.task.cancel()
        asking = nil
        index = nil
        wanted = false
        failure = nil
        answers = [:]
        last = []
    }

    private func reverseRows(_ q: String) -> PanelResults {
        guard let index else {
            if let failure {
                return PanelResults([PanelItem(title: failure, iconPath: nil, symbol: "exclamationmark.triangle",
                                               kind: ItemKind(label: "Try Again", standalone: true), keepsOpen: true) { [unowned self] in
                    self.failure = nil
                    prepare()
                    host.refresh(Self.reverseName)
                }])
            }
            wanted = true
            if preparing == nil { prepare() }
            return PanelResults([PanelItem(title: progress, iconPath: nil, keepsOpen: true, busy: true) {}])
        }
        let text = q.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard text.count >= 3 else { last = []; return .empty }
        if let found = answers[text] { last = found } else { ask(text, index) }
        if last.isEmpty, let failure {
            return PanelResults([PanelItem(title: failure, iconPath: nil, symbol: "exclamationmark.triangle", keepsOpen: true) {}])
        }
        let found = last
        return PanelResults(count: found.count) { [unowned self] i in wordRow(found[i].word, score: found[i].score) }
    }

    private func wordRow(_ word: String, score: Float) -> PanelItem {
        let entry = dictionary.entry(word, definitions: definitions, thesaurus: thesaurus)
        let whole = outline(entry)
        let match = "\(Int((max(0, min(1, score)) * 100).rounded()))%"
        return PanelItem(title: word, iconPath: nil, kind: ItemKind(label: DictionaryText.label(entry.senses.first?.partOfSpeech) ?? ""),
                         detail: { PanelDetail(id: "word\u{1}" + word, preview: .text(whole), wrapsWords: true,
                                               information: [("Word", word, nil), ("Match", match, nil)]) },
                         action: copy(word))
    }

    /// Reads the index made for these settings from disk. Without one, makes it when dictionary:reverse
    /// is open (`wanted`); the row there shows how far it is.
    private func prepare() {
        preparing?.cancel()
        failure = nil
        progress = "Reading the word index"
        let settings = settings
        preparing = Task { [weak self] in
            let stamp = settings.stamp
            let kept = await Task.detached(priority: .userInitiated) { () -> WordIndex? in
                guard let index = try? WordIndex.load(from: WordIndex.storeURL), index.stamp == stamp else { return nil }
                return index
            }.value
            guard let self, !Task.isCancelled else { return }
            if let kept { return ready(kept) }
            guard wanted else { preparing = nil; return }
            do {
                let made = try await WordIndexer.build(settings) { [weak self] done, total in
                    Task { @MainActor [weak self] in self?.report(done, total) }
                }
                guard !Task.isCancelled else { return }
                ready(made)
            } catch {
                guard !Task.isCancelled else { return }
                NSLog("raymarch: dictionary:reverse: \(error)")
                preparing = nil
                failure = (error as? ConfigError)?.description ?? error.localizedDescription
                host.refresh(Self.reverseName)
            }
        }
    }

    private func ready(_ made: WordIndex) {
        index = made
        preparing = nil
        answers = [:]
        host.refresh(Self.reverseName)
    }

    private static let count: NumberFormatter = {
        let f = NumberFormatter()
        f.numberStyle = .decimal
        return f
    }()

    private func report(_ done: Int, _ total: Int) {
        guard preparing != nil, index == nil else { return }
        func n(_ x: Int) -> String { Self.count.string(from: x as NSNumber) ?? String(x) }
        progress = total == 0 ? "Reading the dictionary" : "Making the word index: \(n(done)) of \(n(total)) words"
        host.refresh(Self.reverseName)
    }

    private func ask(_ text: String, _ index: WordIndex) {
        guard asking?.text != text else { return }
        asking?.task.cancel()
        let settings = settings, limit = limit
        let task = Task { [weak self] in
            do {
                let vector = try await WordIndexer.embed([Embeddings.query(text, model: settings.model)], settings, timeout: 30)[0]
                let found = index.nearest(vector, limit: limit)
                guard let self, !Task.isCancelled else { return }
                if answers.count > 500 { answers = [:] }
                answers[text] = found
                asking = nil
                failure = nil
                host.refresh(Self.reverseName)
            } catch {
                guard let self, !Task.isCancelled else { return }
                asking = nil
                failure = (error as? ConfigError)?.description ?? error.localizedDescription
                host.refresh(Self.reverseName)
            }
        }
        asking = (text, task)
    }
}
