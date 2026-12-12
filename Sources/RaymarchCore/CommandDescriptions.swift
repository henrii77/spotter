import Foundation

/// What each built-in command does, in plain words, for semantic search: the id alone ("macos:caffeinate")
/// tells a model little, so "keep awake" or "prevent sleep" would not find it. Each text says what the
/// command does and the other words people use for it.
public enum CommandDescriptions {
    public static func script(name: String) -> String {
        "Run \(name), a user-defined shell command"
    }

    public static let all: [String: String] = [
        "pick_color": "Pick a color from anywhere on the screen with an eyedropper and copy its hex code",
        "color_history": "Show the colors picked before; color palette history",
        "macos:sleep": "Put the Mac to sleep now; suspend the computer",
        "macos:restart": "Restart the Mac; reboot the computer",
        "macos:shut_down": "Shut down the Mac; power off the computer, turn it off",
        "macos:empty_trash": "Empty the Trash; delete the files in the bin for good and free disk space",
        "macos:caffeinate": "Keep the Mac awake: prevent sleep and stop the display from turning off or dimming, like coffee. Run again to let it sleep",
        "macos:procs": "Find running processes by name or PID, sorted by CPU use. See memory use and terminate or force kill a process",
        "macos:ports": "Find which process uses a listening TCP or UDP port. Search by port number and terminate or force kill its owner",

        "transcribe:record": "Dictate: record speech from the microphone and type the text; voice to text, speech recognition",
        "transcribe:record_send": "Dictate a message: record speech, type the text and press return to send it",
        "transcribe:history": "Show the texts dictated before; transcription history",
        "transcribe:paste_last": "Paste the last dictated text again",
        "transcribe:models": "Choose the speech recognition model for dictation; download whisper models",

        "airdrop:clipboard": "Send the copied text or file to a nearby Apple device with AirDrop",
        "airdrop:send": "Share files to a nearby iPhone, iPad or Mac with AirDrop",
        "airdrop:receive": "Receive files from a nearby device with AirDrop; make this Mac visible to everyone",
        "taildrop:send": "Send files to another of your devices over Tailscale with Taildrop",
        "taildrop:clipboard": "Send the copied text or file to another device over Tailscale with Taildrop",
        "taildrop:receive": "Receive files sent to this Mac over Tailscale with Taildrop",

        "pdf:open": "Find and open a PDF document; read a pdf file",
        "dictionary:search": "Look up a word in the dictionary: its definition, meaning, synonyms and origin; thesaurus",
        "ai:ask": "Ask a local AI model (Qwen) a question and read its answer; chat, LLM, assistant",
        "dictionary:reverse": "Reverse dictionary: describe a meaning and find the word for it",
        "system_settings:search": "Open a pane of System Settings; macOS preferences, control panel",
        "menu_bar:search": "Search and click the menu items of the front app; run a menu command",
        "keepassxc:search": "Search the KeePassXC password database and copy a password",
        "symbols:emoji": "Find and insert emoji. Search for smileys, faces, hearts, animals, food, flags and gestures to paste or copy",
        "symbols:unicode": "Find and insert Unicode characters and symbols. Search for arrows, math, currency, keyboard keys, box drawing, Greek letters and special characters by name or code point",
        "clipboard:history": "Show what was copied before; clipboard history, paste an old copy",
        "clipboard:typewrite": "Type the copied text as key presses, for places where paste does not work",
        "wifi:join": "Join a Wi-Fi network; connect to wireless internet, list networks",
        "bluetooth:devices": "List paired Bluetooth devices and battery levels. Connect or disconnect wireless headphones, keyboards, mice and other accessories",

        "passwords:search": "Find a saved password and copy it; login credentials, password manager",
        "passwords:username": "Find a saved login and copy its username or email",
        "passwords:add": "Save a new password or login to the password manager",
        "passwords:sync": "Sync the passwords with other devices",
        "passwords:import": "Import passwords from a CSV export of Apple Passwords or another password manager",
        "passwords:browser_setup": "Set up password autofill in the web browser",
        "passwords:sites": "List the websites that have saved logins",
        "passwords:audit": "Check passwords for weak, reused or leaked ones; security audit",
        "passwords:lock": "Lock the password manager vault",

        "downloads:show_last": "Show the most recently downloaded file in Finder; latest download",
        "downloads:show_last_media": "Show the most recently downloaded image or video",

        "ai:self_modify": "Ask an AI agent to change Spotter itself; edit the launcher's code",
        "raymarch:dredge": "Find apps and commands hidden from the search (buried) and put them back; unhide, restore",
        "ai:close_self_modify": "Stop and close the agent that changes Spotter",
        "raymarch:restart": "Restart Spotter; relaunch and reload the launcher",
        "raymarch:self_update": "Update Spotter to the newest version",
        "raymarch:pick_icon": "Choose the look of the Spotter app icon",
        "raymarch:usage": "Show how often each command was run; statistics",
        "raymarch:settings": "Show and change the Spotter settings; configuration, preferences",
        "raymarch:keybinds": "Show the keyboard shortcuts and hotkeys; key bindings",
        "raymarch:extensions": "Turn extensions on or off; enable or disable plugins",

        "brew:install": "Install a package or app with Homebrew",
        "brew:uninstall": "Remove a package or app installed with Homebrew",
        "brew:upgrade": "Upgrade all Homebrew packages and apps to their newest versions; update software",

        "screenshot:screen": "Take a screenshot of the whole screen; screen capture",
        "screenshot:area": "Take a screenshot of an area of the screen; capture a region, snip",
        "screenshot:ocr": "Copy the text in an area of the screen; text recognition, OCR, read text from an image",

        "spotify:play_pause": "Play or pause the music in Spotify; toggle playback",
        "steam:games": "Search and start the installed Steam games; play a game",
        "rex:agents": "Show the AI coding agents running in Rex terminals",
        "herdr:agents": "Show the AI coding agents running in Herdr terminals",
    ]
}
