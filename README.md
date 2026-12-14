<img src="assets/icons/launcher.png" width="80" height="80" alt="Spotter app icon">

# Spotter

Spotter is a keyboard launcher for macOS. Search apps and files, run commands and scripts, or paste from clipboard history in a single panel.

![Spotter launcher with sample commands](docs/screenshots/classic-launcher.png)

## Build and run

On a Mac with the Swift toolchain and Xcode Command Line Tools installed, run the following in Terminal.

```sh
git clone https://github.com/henrii77/spotter.git
cd spotter
export SPOTTER_WITHOUT_VAULT=1
make run
```

The default launcher shortcut is **Option–Space**. Type a name and press **Return** to open the selected result, or **⌘K** to see its actions.

## Extensions

| Extension | Commands or settings | Use |
| --- | --- | --- |
| Files | General search or ⌘2 | Search the persistent local filename index for files and folders under `[extensions.files].paths`. Return opens a result. Press ⌘O on a file to choose an application for this opening. In Actions (⌘K), choose Reveal in Finder, Copy Path (⌃⌘C), or Copy File URL. For files, Copy File (⌘C) puts a file reference on the clipboard for pasting in Finder. For folders, ⌘C copies the path. |
| Symbols | `symbols:emoji`, `symbols:unicode` | Find a character by name or code point. Press `Return` to paste or `⌘C` to copy. |
| Clipboard | `clipboard:history`, `clipboard:typewrite` | Paste an earlier copy or type the clipboard as keystrokes. |
| macOS | `macos:procs`, `macos:ports` | Find a process by CPU use or see which process owns a port. |
| Rex | ⌘4 | Search for an agent from the launcher or press ⌘4 to browse live panes. Return resumes the selected conversation in Rex Quick Terminal using the agent’s own command. Use Rex’s native close controls or click outside to dismiss Quick Terminal. Spotter cleans up its temporary chat tab on dismissal. Rex handles Escape and ⌘W. If Spotter reused an existing pane, it returns that pane to its tab. ⌘Return opens the session in the main Rex window. |
| Devices | `bluetooth:devices`, `wifi:join` | Connect a paired or nearby Bluetooth device, or join a Wi-Fi network. |
| App removal | `[extensions.uninstall]` | Select an app and press `⌘X`. Review its files before removal. For a Homebrew cask, Spotter also runs `brew uninstall --zap --force`. |
| Semantic search | `[extensions.semantic]`, `dictionary:reverse` | Find an app, command, or word by meaning. Both need a local embeddings server. For reverse lookup, set `reverse = true` in `[extensions.dictionary]`. |
| Transcription | `transcribe:record`, `transcribe:history`, `transcribe:models` | Dictate on device, browse past transcripts, or check model downloads. |

Spotter lists Rex and Herdr panes, Claude and Perplexity windows, and recognized AI tabs in Brave, Chrome, Edge and Safari. Window and tab discovery uses macOS Accessibility. For foreground agent processes in Ghostty, Terminal and iTerm2, Spotter uses Automation to select the matching terminal. Spotter excludes ChatGPT windows and browser tabs from agent discovery.

For Codex Desktop, Spotter checks the local Codex App Server every two seconds while the launcher is open. Active desktop threads appear as Running or Waiting. Finished threads appear as Unread only when the server reports a completed turn that needs attention. Return opens the exact thread through its Codex link. Codex manages the read marker, so opening a chat in the desktop app also clears the result. This requires the desktop app and its local control socket. Spotter uses the experimental read-state fields from the local thread index and skips Codex results when the server is unavailable. For work hosted by a separate desktop server, Spotter checks the local thread writer lock and the latest turn’s status and timestamps. It requests no message items.

**Search shortcuts.** In the launcher, ⌘1 searches applications, ⌘2 searches files and folders, ⌘3 searches commands, and ⌘4 searches agents. Switching keeps the text you have typed.

**File search.** General search and the files-only scope (⌘2) share a local filename index. The first crawl runs in the background and publishes results as folders finish. Later launches can query the saved index immediately while Spotter reconciles changes. Configure the folders and exclusions under `[extensions.files]`. Spotter indexes names, paths and filesystem metadata.

## Raycast script commands

Place executable scripts directly in `~/scripts`. Spotter reads the Raycast v1 metadata and lists each command under its `@raycast.title`. Adding, editing, renaming, or removing a script refreshes the launcher automatically. The script runs only when invoked, using its shebang and its containing directory.

Silent commands run in the background. Compact, fullOutput, and inline commands show their output after invocation. Scripts can take one text argument. Other input types and multi-argument scripts are skipped.

## Configuration

Search for **Spotter Settings** or edit `~/.config/raymarch/config.toml` (under `$XDG_CONFIG_HOME` if set). This example adds a command that speaks the text you enter.

```toml
[scripts.say]
name = "Speak text"
run = "say -- {query}"
argument = "text to speak"
```

## Development

Run these targets from the checkout with `SPOTTER_WITHOUT_VAULT=1` exported as above.

| Command | Use |
| --- | --- |
| `make check` | Validate the config and print its path. |
| `make test` | Run the test suite. |
| `make bench` | Measure launcher performance on your Mac. |
| `make app` | Build the macOS app bundle at `.build/Spotter.app`. |
