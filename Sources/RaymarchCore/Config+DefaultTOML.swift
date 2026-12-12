import Foundation

extension Config {
    /// The default config; it is also written out verbatim on first run, so it doubles as documentation.
    public static let defaultTOML = """
    # Raymarch configuration. Any key left out falls back to the default shown here.

    # Global shortcut that shows/hides the launcher.
    hotkey = "alt+space"

    # Start Raymarch when you log in. Applies to the installed app (make install), not make run.
    launch_at_login = true
    # Apply changes to this file as soon as it is saved, also while the launcher is open.
    live_reload = true
    # Close the launcher when focus moves to another window or app. false = it stays open (e.g. while
    # transcribing) until you close it: escape, or the hotkey, which first brings it back to focus.
    close_on_focus_loss = true

    [search]
    # Directories scanned for .app bundles, or single .app bundles. "~" expands to your home directory.
    paths = [
      "/Applications",
      "/System/Applications",
      "/System/Applications/Utilities",
      "~/Applications",
      "/System/Library/CoreServices/Finder.app",
    ]
    # How many directory levels below each path to descend.
    max_depth = 2
    # true = list every app as soon as the launcher opens; false = only after typing.
    expanded = true
    # Put frequently and recently launched apps and commands first.
    rank_by_usage = true
    # With text typed, list matching agents (rex, herdr) after apps, commands, settings and files;
    # false = before them. With nothing typed they stay at the top.
    agents_last = true
    # The most characters of an agent's folder on the right of its row, so a long path does not move the
    # other text. A longer path shows as its last folder, cut with "…" if that is too long. 0 = the whole path.
    agent_folder = 12
    # true = the root search opens with the text it had when the launcher closed, selected,
    # so typing replaces it; false = it opens empty.
    keep_query = false
    # true = a saved link can have an alias. Type the alias, a space, then the address (`gh github.com`)
    # and press save_link to save the link with the alias. On a saved link, set_alias takes an alias. Type the
    # alias to find the link; with exactly the alias typed, the link is first, so Enter opens it.
    # false = the alias is not used.
    link_aliases = true
    # true = a saved link shows the icon of its site (the favicon) in the search. Raymarch gets the icon
    # from the site when the link is saved, and at start for a saved link that has none. The icons are
    # kept in ~/Library/Caches/raymarch/favicons. false = saved links show the link symbol, and no
    # icon is fetched.
    link_favicons = true
    # true = two or more typed words that match nothing in their order match in any order, after all
    # other matches: `import p` finds passwords:import. false = only in the order typed.
    any_word_order = true
    # Commands (by id) that are always listed last when text is typed, also when nothing matches, e.g.
    # ["ai:self_modify", "dictionary:search", "menu_bar:search"]. Enter on one gives it the typed
    # text if it takes text: self_modify starts the agent on it, the others open with it as their search.
    # A script with an argument runs on the typed text, asking first if confirm = true.
    # A command the text matches stays in its place and is not listed twice. A command of an extension
    # that is off is left out.
    fallbacks = []

    # Colors are #RRGGBB or #RRGGBBAA.
    [appearance]
    # Size and place match Raycast's default window: 750x474, centered,
    # its top edge top_offset points below the top of the screen.
    width = 750
    height = 474
    top_offset = 137
    row_height = 38
    padding = 8
    font = ""       # empty = system font
    font_size = 14
    background = "#1c1c1c99"
    foreground = "#F2F2F2"
    dimmed = "#B0B0B0"
    accent = "#C8C8C8"   # UI accents: running apps' kind, highlighted messages
    symbols = ""         # command symbols; empty = accent
    working = "#dbbc7f"  # title and spinner of a coding agent that is working (rex, herdr)
    self_modify = "#d699b6" # the same for an agent ai:self_modify started
    finished_agent = "#7fbbb3" # a finished self_modify agent, at the top until you open it
    blocked_agent = "#e67e80" # an agent that is blocked: it waits for you
    selection = "#ffffff19"
    border = "#545454"
    border_width = 1
    corner_radius = 8
    glass = false        # liquid glass behind the window, tinted with background (blur before macOS 26)
    show_icons = true
    eye = false           # an eye at the right of the search bar, in dimmed: iris and pupil follow the mouse pointer; false = no eye
    eye_recording = "#66aaff" # the pupil glows in this color while transcribe records and transcribes, as the hexagon does; empty = no change
    eye_sending = "#ff3b30" # the same for transcribe:record_send: the pupil goes gently from one color to the other; empty = eye_recording
    footer = true        # bar along the bottom: messages and the actions shortcut
    terminal_fit = true  # agent terminal previews scale text to fill their width, up to font_size; false = fixed small text
    actions_menu = "right" # corner the actions and hotkey popups open in: left or right
    actions_search = true  # the actions menu has a search field: typing there filters the actions; false = no field
    placeholder = "Search apps and commands…"

    # Keys inside the launcher. Each action takes a list of combos.
    [keybinds]
    next = ["down", "ctrl+n", "tab"]
    previous = ["up", "ctrl+p", "shift+tab"]
    launch = ["return"]
    close = ["escape"]
    # Clear the search text, typed or not (kept text, text a submenu opens with). With no text the key
    # does its other action, so clear = ["escape"] clears first and closes (or goes back) second.
    clear = []
    # In a submenu, go up one level at once, with the search text cleared. It comes before clear and close:
    # with clear = ["escape"], back = ["escape"] makes escape clear first only in the root search.
    back = []
    actions = ["cmd+k"]      # menu of actions for the selected item; in the menu it closes it, and typing goes to the search bar again
    set_hotkey = ["cmd+h"]   # record a global hotkey for the selected app or command, skipping the menu
    bury = ["cmd+b"]         # hide the selected app or command from the root search (Actions > Bury); raymarch:dredge brings it back
    quit = ["cmd+q"]         # quit the selected app if it is running
    force_quit = ["cmd+f"]   # force quit a running app, or ask before sending SIGKILL in macos:procs and macos:ports
    restart = ["cmd+r"]      # quit the selected app and reopen it
    zoom_in = ["cmd+=", "cmd+shift+="]  # bigger text and rows; fewer rows fit
    zoom_out = ["cmd+-"]                # smaller text and rows; more rows fit
    zoom_reset = ["cmd+0"]              # back to the sizes under [appearance]
    scroll_up = ["ctrl+u"]              # up a third of the rows on screen; in an agent's terminal, back half of it
    scroll_down = ["ctrl+d"]            # down a third of the rows on screen; in an agent's terminal, forward half of it
    toggle_agents = ["ctrl+a"]          # show or hide coding agents (rex, herdr) in the root search
    open_in_app = ["cmd+return"]        # show the selected agent in rex or herdr
    toggle = ["space"]                  # in raymarch:extensions, turn the selected extension on or off (as Enter does)
    close_agent = ["cmd+w"]             # on an agent or in its terminal preview, close its pane in rex
    # On a typed web address: save it (Actions > Save Link). Saved links show in the root search when the
    # typed text matches them; on a saved link the key removes it. They are kept in
    # $XDG_DATA_HOME/raymarch/links.json. See link_aliases under [search] for aliases.
    save_link = ["cmd+d"]
    # On a saved link, with link_aliases on: type an alias for it and press Enter (Actions > Set Alias).
    # With nothing typed, Enter removes the alias the link has. On an app or a command: type its aliases,
    # separated by commas, and press Enter; they go under [aliases]. With nothing typed, Enter removes them.
    set_alias = ["cmd+e"]
    # On an entry of passwords:search, passwords:username or keepassxc:search: copy the password (or the
    # user name) and do not paste it (Actions > Copy Password). On a saved network of wifi:join: copy its
    # password. In symbols:emoji and symbols:unicode: copy the symbol. With text selected in the search field, cmd+c copies that text.
    copy = ["cmd+c"]
    # On an app, with [extensions.uninstall] on: show what uninstalling it removes (Actions > Uninstall).
    # Nothing is removed before Enter in that view.
    uninstall = ["cmd+x"]
    # On a command: disable it (Actions > Disable). Its id goes into disabled under [commands].
    disable_command = ["cmd+d"]

    # Global hotkeys for apps (by name) and commands (by id). Set them from the launcher with
    # Actions > Set Hotkey or set_hotkey; Raymarch writes them here.
    [hotkeys.apps]

    [hotkeys.commands]
    "clipboard:history" = "alt+v"   # an empty string turns a default hotkey off
    "transcribe:record" = "f5"      # hold to record
    "transcribe:paste_last" = "cmd+alt+v"
    "downloads:show_last_media" = "alt+shift+f"

    # Commands (by id) whose keys work only while the launcher is open, so other apps keep them,
    # e.g. "ai:self_modify" = "cmd+s". With text typed, self_modify's key starts the agent on that
    # text at once.
    [hotkeys.launcher]

    # Color picker: "Pick Color" shows a magnifier; clicking copies the color under it.
    # Picked colors are kept in "Color History", in $XDG_DATA_HOME/raymarch/colors.json.
    [color_picker]
    hotkey = ""          # e.g. "alt+c"; empty = only from the launcher
    format = "hex"       # hex (#A7C080), rgb (rgb(167, 192, 128)) or hsl (hsl(83, 34%, 63%))
    max_items = 50
    placeholder = "search colors"

    [macos]
    # Seconds between updates while macos:procs or macos:ports is open (0.5 to 3600).
    # macos:procs lists processes by CPU use. Type a name or PID.
    # macos:ports lists TCP listeners and unconnected UDP ports. Type a port number to find it.
    # Enter asks before sending SIGTERM. Use force_quit or Actions > Force Kill to send SIGKILL.
    # If the process needs administrator privileges, confirm the retry in the launcher.
    refresh = 2

    # The app icon shown in Finder, Spotlight and the launcher: a picture.
    # It is put into the bundle when the app is built, so run make install after changing it.
    # Preview it with: raymarch --icon icon.png (or --icon-sheet sheet.png for every style).
    # raymarch:pick_icon shows every style, sets style, then builds and installs from the source if it is there.
    [icon]
    style = "launcher"  # launcher, eye_light, eye_green or eye_dark

    # Apps (by name) and commands (by id) hidden from the root search, and from semantic search. Their
    # hotkeys still work. keybinds.bury (cmd+b) adds one; raymarch:dredge lists them, and Enter there
    # puts one back. Removing it here does the same.
    [buried]
    apps = []
    commands = []

    # Commands (by id, e.g. "keepassxc:search") that are off: they are not listed, and their hotkeys do
    # nothing. keybinds.disable_command (cmd+d) on a command adds it here; remove an id to get the command back.
    [commands]
    disabled = []

    # Built-in commands are listed in the launcher next to apps. Give each a symbol:
    # an SF Symbol name (e.g. "arrow.clockwise"), "raymarch" for Raymarch's logo ([icon]),
    # or any short text such as an emoji.
    # Symbols are drawn in appearance.symbols. Commands without a symbol show "?".
    # Browse names in the SF Symbols app.
    [commands.symbols]
    # Script symbols go here under "script:<id>" to override the script's symbol.
    # "script:say" = "speaker.wave.2"
    # "script:ip" = "globe"
    pick_color = "eyedropper"
    color_history = "paintpalette"
    # Extension commands, and the macos: ones, are named "<name>:<command>", quoted as keys.
    "macos:sleep" = "moon"
    "macos:restart" = "restart"
    "macos:shut_down" = "power"
    "macos:empty_trash" = "trash"
    "macos:caffeinate" = "cup.and.saucer"
    "macos:procs" = "waveform.path.ecg"
    "macos:ports" = "network"
    "raymarch:restart" = "arrow.clockwise"
    "raymarch:self_update" = "arrow.down.app"
    "clipboard:history" = "clipboard"
    "clipboard:typewrite" = "keyboard"
    "symbols:emoji" = "face.smiling"
    "symbols:unicode" = "character.textbox"
    "dictionary:search" = "book"
    "dictionary:reverse" = "text.magnifyingglass"
    "raymarch:settings" = "gearshape"
    "raymarch:keybinds" = "keyboard"
    "raymarch:extensions" = "puzzlepiece.extension"
    "raymarch:usage" = "chart.bar"
    "raymarch:pick_icon" = "photo.on.rectangle"
    "ai:self_modify" = "raymarch"
    "ai:close_self_modify" = "xmark.circle"
    "rex:agents" = "sparkles"
    "herdr:agents" = "sparkles"
    "brew:install" = "shippingbox"
    "brew:uninstall" = "trash"
    "brew:upgrade" = "arrow.triangle.2.circlepath"
    "system_settings:search" = "gearshape.2"
    "menu_bar:search" = "menubar.rectangle"
    "screenshot:screen" = "display"
    "screenshot:area" = "rectangle.dashed"
    "screenshot:ocr" = "text.viewfinder"
    "keepassxc:search" = "key"
    "passwords:search" = "lock.shield"
    "passwords:username" = "person.text.rectangle"
    "passwords:add" = "plus.rectangle.on.rectangle"
    "passwords:sync" = "arrow.triangle.2.circlepath"
    "passwords:import" = "square.and.arrow.down"
    "passwords:browser_setup" = "puzzlepiece.extension"
    "passwords:sites" = "link"
    "passwords:audit" = "checklist"
    "passwords:lock" = "lock"
    "pdf:open" = "doc.richtext"
    "spotify:play_pause" = "playpause"
    "steam:games" = "gamecontroller"
    "transcribe:record" = "mic"
    "transcribe:record_send" = "return"
    "transcribe:history" = "text.quote"
    "transcribe:paste_last" = "doc.on.clipboard"
    "transcribe:models" = "arrow.down.circle"
    "taildrop:send" = "paperplane"
    "taildrop:receive" = "tray.and.arrow.down"
    "taildrop:clipboard" = "doc.on.clipboard"
    "airdrop:clipboard" = "doc.on.clipboard"
    "airdrop:send" = "airplayaudio"
    "airdrop:receive" = "tray.and.arrow.down"
    "wifi:join" = "wifi"
    "bluetooth:devices" = "antenna.radiowaves.left.and.right"
    "downloads:show_last" = "arrow.down.doc"
    "downloads:show_last_media" = "photo.on.rectangle"

    # Extensions: optional features, each under [extensions.<name>].
    # Their commands are listed with the others as "<extension>:<command>", e.g. "keepassxc:search",
    # and take hotkeys under [hotkeys.commands] like any other: "keepassxc:search" = "cmd+shift+k".
    # symbols:emoji opens a grid of emoji; symbols:unicode a grid of every named Unicode character, common
    # ones (arrows, math, currency, keyboard keys, box drawing, Greek) first. Search by name or keyword;
    # in symbols:unicode also by code point ("U+2318" or "2318").
    # Arrow keys move between cells. Page Up and Page Down scroll one page.
    # Enter pastes with Accessibility permission and copies without it. Cmd+C copies only.
    # Recently used symbols show first when the search is empty.
    [extensions.symbols]
    enabled = true
    cell_size = 52       # target cell size in points; cells fill the width under [appearance]
    skin_tone = ""       # preferred emoji tone: "", "light", "medium-light", "medium", "medium-dark", "dark"
    emoji_placeholder = "search emoji"
    unicode_placeholder = "search unicode"

    # Raymarch itself: raymarch:restart quits Raymarch and opens it again. raymarch:self_update has
    # Homebrew upgrade Raymarch and raymarch-transcribe in the background, then restarts Raymarch if one
    # changed; a row at the top of the root search shows its step, and Enter on it opens the log. raymarch:settings
    # and raymarch:keybinds search the settings and the shortcuts: Enter flips a true/false one or types a
    # new value, written into this file. raymarch:usage lists every command with how many times it was run,
    # by the launcher or a hotkey, the most used first. raymarch:pick_icon lists the icon styles with a picture of each;
    # Enter sets icon.style, then builds and installs Raymarch from its source (self_modify_dir) and restarts it.
    [extensions.raymarch]
    enabled = true
    settings = true                      # list raymarch:settings
    keybinds = true                      # list raymarch:keybinds
    extensions = true                    # list raymarch:extensions: every extension with its commands; Enter or space (keybinds.toggle) turns one on or off
    # ai:self_modify: type a change and a Claude Code agent makes it in Raymarch's source, in a
    # new Rex session; Rex starts a headless server if none is running. Agents need the rex extension
    # to show in the launcher. ai:close_self_modify ends the Rex sessions of all those agents.
    self_modify_dir = ""                 # Raymarch's source; empty = where this build was made (the main checkout, for a build from a git worktree)
    self_modify_rex = ""                 # the rex command; empty = find it on the PATH or inside Rex.app
    self_modify_command = "claude"       # the agent, run with your login shell's environment
    self_modify_model = "claude-opus-5-5"
    self_modify_effort = "medium"        # low, medium, high, xhigh or max; empty = the agent's default
    self_modify_permission_mode = "auto" # acceptEdits, auto, bypassPermissions, …; empty = ask
    self_modify_notify = true            # a notification when the agent finishes (needs the rex extension); it then leads the root search until you open it
    self_modify_notify_opens_agent = true # clicking the notification shows the agent's pane in Rex; false = opens the launcher
    self_modify_mute = false             # true = mute the self_modify agent's tab in Rex: no Rex sound or notification when it finishes
    self_modify_context = "You are changing Raymarch, a keyboard launcher for macOS written in Swift with AppKit, from inside Raymarch itself: the user typed the request into Raymarch's ai:self_modify command and is not watching this terminal, so don't ask questions; decide, make the change and finish. Sources/Raymarch holds the app and Sources/RaymarchCore the parts with tests. Every setting, with its documented default, is in Config.defaultTOML in Sources/RaymarchCore/Config.swift. Meet a request with a change to the user's config file when a setting already covers it, and with a code change otherwise, adding a setting for new behavior. Follow AGENTS.md and the user's CLAUDE.md. After a code change run make test, commit, then run make install, which merges your branch into main, rebuilds Raymarch from main and restarts it, so the installed copy has the work of every agent; it waits while Raymarch is recording or another install runs, so let it. If it stops on a merge conflict or a failed test, fix that on your branch, commit and run it again. Never install in another way. Commit in every git repository you change."

    # Clipboard history: copied text is remembered; clipboard:history browses it.
    # clipboard:typewrite types the clipboard's text key by key into the frontmost app, for fields that
    # refuse a paste (needs Accessibility permission). Escape, or a second run, stops the typing.
    # Copies marked as concealed (e.g. by password managers) are never recorded.
    [extensions.clipboard]
    enabled = true
    max_items = 200
    # Keep history across restarts, in $XDG_DATA_HOME/raymarch/clipboard.json (~/.local/share by default).
    persist = true
    # Paste into the frontmost app after choosing an entry (needs Accessibility permission).
    # When false, or without permission, the entry is only copied. The copy keybind (⌘C) only copies.
    paste = true
    placeholder = "search clipboard"
    # Milliseconds between the keys of clipboard:typewrite; more for a field that drops characters.
    typewrite_delay_ms = 8

    # Dictionary: dictionary:search looks up what you type, or the selected word, in the macOS dictionaries.
    # The list has the definitions, the synonyms and the origin, with the part of speech short at the right
    # ("adj."); the pane beside it has the whole text of the selected one, with its examples.
    # Names are as shown in Dictionary.app's settings; part of a name is enough.
    [extensions.dictionary]
    enabled = true
    definitions = ""     # empty = the system default dictionary
    thesaurus = ""       # empty = the first thesaurus found, e.g. "Oxford American Writer’s Thesaurus"
    placeholder = "define a word"
    use_typed = true     # its hotkey, pressed with text typed in the root search, looks up that text; false = the selected word
    keep_open = true     # dictionary:search and dictionary:reverse stay open when focus moves to another window or app, so you can read while you work there; escape or the hotkey closes them. false = as close_on_focus_loss says
    # dictionary:reverse finds a word from its meaning: "fear of small spaces" finds claustrophobia. A local
    # embedding model compares the typed text with the definitions of each word. Needs an OpenAI-compatible
    # embeddings server on this Mac, e.g. oMLX with EmbeddingGemma 2; nothing leaves the Mac. The first time
    # it opens, each word of reverse_words that the dictionary has is embedded (50,000 words in about 90
    # seconds; raymarch --index-words does it ahead). The vectors are kept in
    # ~/Library/Caches/dev.raymarch.Raymarch/words.index, and made again when a setting below changes.
    reverse = false
    reverse_placeholder = "describe a word"
    reverse_url = "http://127.0.0.1:8000/v1"   # the server; /embeddings is added
    reverse_model = "embeddinggemma-2-bf16"
    reverse_api_key = ""         # sent as a Bearer token; empty = none
    reverse_dimensions = 256     # numbers in each vector: 128, 256, 512 or 768 with EmbeddingGemma; 0 = the model's own. Fewer is a smaller index
    reverse_words = "/usr/share/dict/words"   # a file with a word on each line
    reverse_limit = 30           # the most words shown

    # Files: names from the local filename index, listed after apps and commands as you type. Each word typed
    # matches the start of a word in the name, so "inv 24" finds "Invoice-2024.pdf".
    [extensions.files]
    enabled = true
    paths = ["~"]                        # folders searched, with everything under them
    exclude = ["Library", "node_modules"] # folders skipped wherever they are; hidden ones always are
    max_results = 8
    min_length = 2                       # characters typed before files are searched

    # Rex: rex:agents lists the coding agents running in Rex's terminals, blocked ones first, and keeps
    # the list current while open. Enter on an agent opens a prompt: type a message to send it, or with
    # nothing typed, Enter shows the agent in Rex. Agents that report their status to Rex
    # are always found; ones that don't are found by the program names under agents.
    [extensions.rex]
    enabled = false
    agents = ["claude", "codex", "gemini", "opencode", "aider", "amp", "cursor-agent", "goose", "crush"]
    cli = ""             # the rex command; empty = find it on the PATH or inside Rex.app
    refresh = 2          # seconds between updates while the list is open
    starting_refresh = 0.4 # the same while an agent Raymarch started is not yet at work in Rex; its row shows at once
    in_root = true       # agents are rows at the top of the root search (only working ones until you type), in place of rex:agents
    colors = true        # an agent's terminal shows in its own colors and styles; false = plain text

    # Herdr: herdr:agents lists the coding agents running in Herdr, the ones that need you first. Enter on
    # one opens a prompt: type a message to send it, or press Enter on nothing to show the agent in Herdr.
    [extensions.herdr]
    enabled = false
    cli = ""             # herdr-core; empty = hc or herdr-core in ~/.local/bin, /opt/homebrew/bin or /usr/local/bin
    app_cli = ""         # herdr-app, which focuses the agent in the window; empty = found the same way
    refresh = 2          # seconds between updates while the list is open
    in_root = true       # agents are rows at the top of the root search (only working ones until you type), in place of herdr:agents

    [extensions.calculator]
    # Typed arithmetic such as 2 * (3 + 4) ^ 2 shows its answer as the first row; Enter copies it.
    enabled = true

    # Plain-language answers as the first row; Enter copies the answer. Dates: "3 days from now", "next friday",
    # "in two weeks", "today + 1 month", "days until christmas", "weeks since jan 1 2026". Units: "5 km to mi",
    # "350f in c", "2 cups in ml", "1 gb to mb". Currencies: "$100 to eur", "20 euros in yen".
    [extensions.natural_calc]
    enabled = false
    currencies = true    # exchange rates from open.er-api.com (no account), fetched at most twice a day; false = no network

    # PDFs: pdf:open lists the PDFs under paths, the newest first, and opens the one you choose in app.
    # While enabled, PDFs found by the files extension in the main search open in app too.
    [extensions.pdf]
    enabled = false
    paths = ["~/Documents", "~/Downloads"]   # folders listed, with everything under them
    app = "Preview"      # a name or path, as `open -a` takes it, e.g. "sioyek"; empty = the default app
    placeholder = "open a pdf"

    # Homebrew: brew:install and brew:uninstall open the search on "brew install " / "brew uninstall ";
    # type a name and choose the entry to run it in place. brew:upgrade upgrades every outdated formula and cask.
    [extensions.brew]
    enabled = true

    # Uninstall: on an app in the root search, Actions > Uninstall (keybinds.uninstall, cmd+x) shows what
    # goes: the app, and its files in ~/Library (settings, caches, containers, saved state, logs, launch
    # agents). Enter on a file keeps it; Enter on the first row uninstalls. The app and its files go to
    # the Trash, so they can be put back. For an app that a Homebrew cask installed, brew then removes the
    # cask (uninstall --zap --force). Finder asks for an administrator when an item needs one.
    # Apps of macOS have no such action.
    [extensions.uninstall]
    enabled = false
    brew = true          # remove an app that a cask installed with Homebrew; false = always the Trash

    # System Settings: system_settings:search searches the panes of System Settings and the options in
    # them, the same ones its own search finds, and opens the one you choose. With nothing typed it lists the panes.
    # In search.fallbacks, or by a key under [hotkeys.launcher], it searches for the text typed in the main search.
    [extensions.system_settings]
    enabled = false
    in_search = true     # also show the best matches in the main search, after apps and commands
    max_results = 3      # how many the main search shows
    min_length = 2       # characters typed before the main search shows any
    symbols = true       # show the symbol of the pane on each row; false = text only

    # Menu bar: menu_bar:search lists every menu item of the app in front, as File › Save, with its
    # shortcut; type to search them and Enter chooses the item, as a click on it would. With the launcher
    # open, the app is the one that was in front before it. Needs Accessibility permission.
    [extensions.menu_bar]
    enabled = false
    apple_menu = false   # also list the items of the Apple menu
    disabled = false     # also list items that are greyed out; choosing one does nothing
    placeholder = "search {app} menus"   # {app} = the name of the app

    # Screenshots to the clipboard: screenshot:screen (every display), screenshot:area (drag a region)
    # and screenshot:ocr (drag a region, copy its text). Needs Screen Recording permission;
    # a grant that macOS shows as on but that does not apply is removed and asked for again.
    [extensions.screenshot]
    enabled = true

    # KeePassXC: keepassxc:search lists a KeePassXC database's entries; Enter pastes the password.
    # Needs keepassxc-cli (brew install --cask keepassxc). The master password is asked for once and
    # kept in the macOS keychain; a wrong one is forgotten and asked for again.
    [extensions.keepassxc]
    enabled = false
    database = ""        # e.g. "~/Passwords.kdbx"
    key_file = ""        # empty = none
    paste = true         # paste into the frontmost app; false only copies (pasting needs Accessibility)
    paste_other = true   # cmd+return (keybinds.open_in_app) on an entry pastes its user name
    clear_after = 30     # seconds until the copied password is cleared from the clipboard; 0 = never
    placeholder = "search passwords"

    # Passwords: Raymarch's own password manager. Entries are sealed on disk (ChaCha20-Poly1305) with a key
    # that the master password opens; the key is kept in the macOS keychain, so the master password is
    # asked for once on each device. passwords:search lists the entries; Enter pastes the password.
    # cmd+return pastes the user name. passwords:username pastes the user name instead, and cmd+return the password. passwords:add makes an entry with a random password.
    # passwords:import lists three sources: a KeePassXC database (needs keepassxc-cli), a Proton Pass
    # export (Settings › Export, no passphrase) and the CSV of Apple Passwords (File › Export All Passwords
    # to File). An import done twice, or on two devices, adds nothing twice. passwords:lock forgets the key
    # on this device.
    # Browser: passwords:browser_setup writes an extension for Chrome and browsers made from it, and shows
    # how to load it. On a login field the extension lists the logins of that site; a click fills one.
    # It asks this app through a socket that only your user can open; the key stays here. A login is
    # for a site by its address, or after you chose it there in the extension's popup. passwords:sites
    # lists the pages where a login was filled; Enter opens one.
    # Sync: your devices in the tailnet that run Raymarch with this extension keep the same entries.
    # Each listens on its Tailscale address only (port) and answers your own devices only; what they
    # send is sealed with the vault's key. The first use on a new device finds the vault of another
    # device that is on and asks for its master password. passwords:sync syncs now and lists each device.
    [extensions.passwords]
    enabled = false
    dir = ""             # where the vault is kept; empty = ~/Library/Application Support/raymarch-vault
    paste = true         # paste into the frontmost app; false only copies (pasting needs Accessibility)
    paste_other = true   # cmd+return (keybinds.open_in_app) on an entry pastes the other field: the user name in passwords:search
    clear_after = 30     # seconds until the copied password is cleared from the clipboard; 0 = never
    sync = true          # sync with your other devices through Tailscale
    port = 47821         # TCP port of the sync, the same on every device
    audit_plaintext = true  # passwords:audit shows the passwords in plain text, and asks for the master password each time it opens
    sync_interval = 300  # seconds between syncs; 0 = only when the vault is used
    browser = true       # answer the browser extension
    # true = the extension's list of logins, save bar and popup have the colors, font, border and corners
    # under [appearance]; false = the browser's own light or dark look. A change shows after a page loads again.
    browser_theme = true
    # Keys of the browser extension on a page and in its popup, written as in [keybinds]; [] = no key.
    # A changed key works in a page after the page loads again. In the list of logins under a field:
    browser_next = ["down", "ctrl+n"]      # choose the next login
    browser_previous = ["up", "ctrl+p"]    # choose the previous login
    browser_fill = ["return"]              # fill the chosen login; with none chosen the key goes to the page
    browser_close = ["escape"]             # close the list
    browser_open = ["alt+down"]            # in a login field: show the list again
    # On the bar that asks to save a login or to update its password:
    browser_save = ["alt+return"]          # save or update
    browser_dismiss = ["alt+escape"]       # not now
    # The key that fills the login used last (cmd+shift+l) and the key that opens the popup are the
    # browser's: set them at chrome://extensions/shortcuts.
    keepassxc_database = ""   # for passwords:import from KeePassXC; empty = choose the file each time
    keepassxc_key_file = ""   # empty = none
    placeholder = "search passwords"

    # Spotify: spotify:play_pause toggles playback. The first use asks for Automation permission.
    [extensions.spotify]
    enabled = false

    # Steam: steam:games lists the games installed in Steam's libraries (path, and each library in its
    # steamapps/libraryfolders.vdf); type to search them, Enter starts one through Steam.
    [extensions.steam]
    enabled = false
    path = "~/Library/Application Support/Steam"
    root_search = true     # also list games matching the root search, after the apps
    min_length = 2         # characters typed before the root search lists games
    placeholder = "search Steam games"

    # Taildrop through the tailscale CLI: taildrop:send sends the files selected in Finder (or copied
    # files, or ones picked in an open panel) to a device you choose; taildrop:receive moves waiting
    # files into download_dir; taildrop:clipboard sends the clipboard (copied files, or text or an image
    # as a new file) without looking at Finder. Reading the Finder selection asks for Automation permission once.
    [extensions.taildrop]
    enabled = false
    cli = ""                      # empty = /opt/homebrew/bin/tailscale, /usr/local/bin or Tailscale.app
    download_dir = "~/Downloads"

    # AirDrop: airdrop:clipboard sends the clipboard (copied files as they are, a link as a link, text or
    # an image as a new file); airdrop:send sends the files selected in Finder, or copied files, or ones
    # picked in an open panel. Either opens the AirDrop window to choose who gets it. airdrop:receive
    # sets who can send to this Mac (Everyone, Contacts Only, No One), opens the AirDrop window, and lists
    # files received with AirDrop, newest first; Enter shows one in Finder.
    [extensions.airdrop]
    enabled = true

    # Downloads: downloads:show_last shows the file added last to path, selected in Finder. Hidden files
    # and downloads that are not complete (.crdownload, .download, .part) are skipped.
    # downloads:show_last_media (⌥⇧F) does the same for the movie or picture added last under media_paths.
    [extensions.downloads]
    enabled = false
    path = "~/Downloads"
    media_paths = ["~/Movies", "~/Pictures"]   # folders searched, with everything under them; a Photos library is not searched

    # Wi-Fi: wifi:join lists the networks in range: the connected one first, then saved ones, then the
    # strongest. Type to search them. Enter joins an open or saved network at once; for another it opens
    # a view that takes the password: type it and press Enter. The password shows while you type it.
    # macOS gives network names only with Location Services permission, asked for the first time.
    # On a saved network the copy keybind (cmd+c, Actions > Copy Password) copies the password macOS
    # keeps for it; macOS asks for an administrator first. The copy is hidden from clipboard history.
    [extensions.wifi]
    enabled = false
    refresh = 10         # seconds between scans while the list is open; 0 = scan once
    clear_after = 30     # seconds until the copied password is cleared from the clipboard; 0 = never
    placeholder = "join a network"

    # Bluetooth: bluetooth:devices lists paired devices, with connected devices first.
    # Type a name to find a device. Enter connects or disconnects it. The list shows
    # the battery level when macOS reports it.
    [extensions.bluetooth]
    enabled = true

    # AI: ai:ask asks a local chat model one question, e.g. Qwen in oMLX on this Mac; nothing
    # leaves the Mac. Type the question and press Return (from the root search, its hotkey or Return on
    # ai:ask asks what is typed); the answer streams into the panel. Return copies the answer; Escape closes the panel.
    # Each question stands alone. Needs an OpenAI-compatible server (POST <url>/chat/completions).
    # The command and its rows show the model's logo (Qwen, Gemma or Gemini, GPT, Claude); a symbol
    # set for ai:ask in [commands.symbols] shows instead.
    # ai:self_modify and ai:close_self_modify are under [extensions.raymarch].
    [extensions.ai]
    enabled = false
    url = "http://127.0.0.1:8000/v1"   # the server; /chat/completions is added
    model = "Qwen4-35B-A3B-oQ4e-mtp"
    api_key = ""         # sent as a Bearer token; empty = none
    system = "Answer briefly and plainly."   # the system prompt; empty = none
    thinking = false     # let a Qwen model reason before it answers: slower, sometimes better
    max_tokens = 0       # the longest answer, in tokens; 0 = the server's limit
    placeholder = ""     # empty = "ask " and the model's family, e.g. "ask Qwen"
    use_typed = true     # from the root search, ask what is typed at once
    keep_open = true     # the panel stays open when focus moves to another app

    # Semantic search: finds apps and commands by what they are, e.g. "video editor" finds iMovie. A local
    # embedding model compares the typed text with each app (its name, its App Store category and the
    # document kinds it opens) and each command (its name). The ones that stand out show after the apps
    # and commands that match by name. Needs an OpenAI-compatible embeddings server on this Mac, e.g.
    # oMLX with EmbeddingGemma 2; nothing leaves the Mac. Each app and command is embedded once; the
    # vectors are kept in ~/Library/Caches/dev.raymarch.Raymarch/embeddings.json. Files are not searched.
    [extensions.semantic]
    enabled = false
    url = "http://127.0.0.1:8000/v1"   # the server; /embeddings is added
    model = "embeddinggemma-2-bf16"
    api_key = ""         # sent as a Bearer token; empty = none
    limit = 4            # the most rows shown
    threshold = 3        # how far a match must stand out from the rest, in standard deviations; lower shows more
    min_chars = 3        # typed characters before it searches

    # Speech to text with NVIDIA Parakeet on device, through raymarch-transcribe (a separate project;
    # make install there). transcribe:record records while its hotkey (F5) is held; letting go
    # transcribes, copies and pastes. From the launcher it starts, and its row at the top stops it.
    # transcribe:record_send does the same, then presses Return, so the text is sent at once.
    # While recording, pressing Hyper (⌃⌥⇧⌘) turns it into record_send; letting go of Hyper turns it back.
    # While a record hotkey is held, cancel_key (Escape) stops and discards the recording, and copy_key (C)
    # stops, transcribes and only copies the text: no paste, and the text stays on the clipboard.
    # transcribe:history lists past transcriptions; Enter pastes one. transcribe:paste_last (⌥⌘V)
    # pastes the newest.
    # The models (Parakeet TDT 0.6B v3, 460 MB; Parakeet CTC 110M, 100 MB, only with a vocabulary) are
    # fetched the first time. Until they are ready nothing records: a record command opens
    # transcribe:models instead, which lists each model and how far its download is; a row at the top of
    # the root search and the menu bar show the progress too. Needs raymarch-transcribe 0.2.0 or later.
    [extensions.transcribe]
    enabled = false
    cli = ""             # raymarch-transcribe; empty = ~/.local/bin, /opt/homebrew/bin or /usr/local/bin
    paste = true         # paste into the frontmost app, then restore the clipboard; false only copies (pasting needs Accessibility)
    sounds = true        # a sound when recording starts, stops and fails
    sound_device = "AirPods"  # play the sounds on the first output whose name contains this; "default" or none connected = system output
    keep_open = true     # transcribe:record leaves the launcher open if it shows; false closes it
    caret_effect = true  # a turning hexagon, drawn by a shader over the screen, around the mouse pointer while recording and transcribing
    device = "builtin"   # the Mac's own microphone, so AirPods keep full quality; "default" = system input, or part of a device name
    warm_mic = true      # keep the microphone on between recordings: recording starts at once, with 0.3 s before the key; macOS shows the microphone in use
    placeholder = "search transcriptions"
    # Words the transcription bends toward: names and terms it would mishear. A second model listens for
    # each one and fixes what sounds like it ("Telphibious" → "Talthybius"), then case, spaces and hyphens
    # ("stormy seas" → "StormySeas"). Real words that sound alike can be pulled too ("herder" → "Herdr").
    vocabulary = []      # e.g. ["Raymarch", "Talthybius", "Typst"]
    remove_fillers = true  # remove um, uh, er, ah, hmm and mm, with their comma or full stop; false keeps them
    cancel_key = "escape"  # while a record hotkey is held: stop and discard the recording; "" = none
    copy_key = "c"         # while a record hotkey is held: stop, transcribe and only copy the text, no paste; "" = none
    menu_bar_progress = true  # while a model downloads, show its progress in the menu bar; its menu lists the models

    # Add a shell command under [scripts.<id>]. The id can use letters, digits, "_" and "-".
    # Use "script:<id>" in hotkeys.commands, hotkeys.launcher, commands.symbols and commands.disabled.
    # Search by the id or name. The name defaults to the id. The symbol defaults to "terminal".
    # run is required. Raymarch loads your login shell environment and starts in your home folder.
    # cwd changes the folder. "~" expands to your home folder, and relative paths start there.
    # Set argument to show a prompt before the script runs. Use {query} as an unquoted shell word,
    # or use "$1" or "$RAYMARCH_QUERY". Raymarch passes empty text when there is no argument.
    # output defaults to "silent". "copy" copies stdout, "paste" copies and pastes it,
    # "show" lists its lines (Enter copies one), and "notify" sends a macOS notification.
    # timeout is in seconds and defaults to 30. confirm defaults to false.
    #
    # [scripts.say]
    # name = "Speak text"
    # run = "say -- {query}"
    # symbol = "speaker.wave.2"
    # argument = "text to speak"
    # output = "silent"
    # confirm = false
    #
    # [scripts.ip]
    # name = "Show public IP"
    # run = "curl -fsS https://api.ipify.org"
    # symbol = "globe"
    # output = "show"
    # cwd = "~"
    # timeout = 10

    # Shortcuts that open apps outside Raymarch are shown next to the app as key caps, so you learn them.
    # They are reminders only: Raymarch never registers them.
    [apps]
    # Window manager configs to import app shortcuts from (AeroSpace, skhd); missing files are skipped.
    import = [
      "~/.config/aerospace/aerospace.toml",
      "~/.aerospace.toml",
      "~/.config/skhd/skhdrc",
      "~/.skhdrc",
    ]

    # Extra or overriding shortcuts by app name, as listed in the launcher. Separate keys with spaces.
    [apps.shortcuts]
    # Safari = "⌥ W"

    # Other names that find apps and commands in the root search, e.g. "ff" for Firefox. Typing an alias
    # matches the item; with exactly the alias typed, the item is first, so Enter opens it. Give one name
    # or a list. Set them in the launcher with set_alias (Actions > Set Alias) on an app or a command;
    # Raymarch writes them here. An alias belongs to one item. Each shows in a small box after the title.
    # Apps by name, as listed in the launcher.
    [aliases.apps]
    # Firefox = "ff"
    # "Visual Studio Code" = ["code", "editor"]

    # Commands by id.
    [aliases.commands]
    # "clipboard:history" = "clip"

    """
}
