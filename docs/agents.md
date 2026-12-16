# Yapshot for coding agents

Use `yapshot` to annotate local images, export GIFs and MP4s, capture the screen,
invite the user to take a photo or record media, and retrieve shared clipboard items.
The CLI prints JSON and exits with status 1 on failure.

## Turn it on

1. Install from source (`cd macos && make install`). This links `~/.local/bin/yapshot` (and
   `shotate`, the old name, which still works the same) and puts
   the `yapshot` skill in `~/.claude/skills`, `~/.codex/skills` and `~/.agents/skills` where those
   folders exist. Anything already there that isn't Yapshot's link is left alone.
2. For app actions, the user can enable **Let Agents Control Yapshot** in the menu bar.
3. Check `yapshot status` for the permissions your task needs.

`status`, local annotation and export work with agent control off. Screen Recording
permission applies to screen captures and screen recordings. Media invitations need
agent control. History also requires the user to enable saving and agent sharing.

## Commands

```sh
yapshot status
yapshot windows                                   # id, pid, app, bundleID, title, frame
yapshot capture window --app Safari --out ~/shots/safari.png
yapshot capture area --rect 100,120,800,500       # points, top-left origin, like Cua
yapshot capture screen --copy                     # --copy also puts it on the clipboard
yapshot record app --app "T3 Code" --for 20       # records 20 s and prints what it saved
yapshot record area --rect 0,0,1440,900           # returns at once...
yapshot stop                                      # ...stop waits until the file is saved
yapshot stop --any                                # also stops a recording the user started
yapshot open ~/shots/safari.png                   # opens the editor
yapshot annotate in.png out.png --marks marks.json
yapshot export rec.mp4 --gif --width 960 --fps 15 --from 2 --to 14
yapshot export rec.mp4 --mp4 --width 1920
```

`export` needs ffmpeg (`brew install ffmpeg`). `annotate` and `export` run without the app.

### Annotation marks

Image pixels, origin at the top left:

```json
[{"tool": "box", "rect": [40, 60, 300, 120], "color": "red"},
 {"tool": "line", "from": [40, 194], "to": [260, 194]},
 {"tool": "arrow", "from": [520, 420], "to": [350, 150], "text": "Click Deploy"},
 {"tool": "step", "at": [360, 90]},
 {"tool": "text", "at": [40, 240], "text": "Then wait for the build", "width": 280},
 {"tool": "redact", "rect": [600, 20, 180, 30]}]
```

On Mac, add `"bend": 30` to a line to move its center 30 pixels to the left of its direction of
travel (up for a left-to-right line). Negative values bend the other way. Omit it for a straight line.
The largest allowed offset is the length of the longer side of the source image.

Tools: line (Mac), arrow, box, ellipse, highlight, redact, text, step, pen (`points`). Colors: red, amber,
blue, green, purple, white. Sizes: thin, medium, thick.

## Ask for a photo, silent video or voice note on Mac

With agent control enabled, ask the user to open a preview or Voice Notes.

```sh
yapshot request photo --message "Show the part number"
yapshot request video --message "Show the whole motion"
yapshot request audio --message "Read the first sentence"
```

A successful reply means the invitation was shown. Dismissal opens no device. The user
clicks **Take Photo** or **Record**, then **Stop** for recordings. For a voice note,
choose **Copy Audio** after recording. Local MCP clients can also list saved Voice Notes
independently of the clipboard setting. If the user enabled history sharing, compare
`yapshot history list` before and after and confirm the intended item with the user.
An unrelated copy can arrive first. Get the chosen ID with `yapshot history get ID`.

## Annotate without a window

Use image pixels from the top left. Inline JSON accepts the same marks as a file or stdin.
This command needs no running app or device permission.

```sh
yapshot annotate input.png output.png --json '[
  {"tool":"highlight","points":[[20,80],[60,105],[150,80]]},
  {"tool":"arrow","from":[260,140],"to":[150,80],"text":"Here"},
  {"tool":"text","at":[30,160],"text":"Detail","plain":true}
]'
```

## What a recording saves

- `screen` and `area`: `<name>.mp4` and `<name>.clicks.json`.
- `app` (and ⇧⌘D): a folder `<name>/` with `<name>.mp4`, `<name>.clicks.json`, `stills/` (the
  first and last frames, and up to 6 more, one 0.6 s after each click, skipped when it would land within 0.8 s of an earlier still, so a click within 0.8 s of the previous click with a still, or in the first half second, gets none; with no clicks, a few evenly spaced ones), `system.log`,
  `app-logs/` and `debug.md`.

`--out` must name something that isn't there yet: Yapshot never records over an existing file or
folder. `stop` ends only a recording an agent started unless you pass `--any`. If a recording
ends before an agent's `stop` (it failed, or the user stopped it), the next `stop` returns how it
ended, and `status` shows it as `lastRecording`.

A reply with both `video` and `warning` is a partial save: saving ran past 90 s, so Yapshot handed
over the video and folder as they were, and the stills and `debug.md` may still appear in the folder.
It exits 0. A reply with `video` and `error` kept what was written, but the recording failed (for
example, the video may be incomplete), and it exits 1.

`clicks.json` lists each mouse click while recording: `t` in seconds from the first frame, `x` and
`y` in video pixels from the top left. Only mouse buttons are noted, never keys.

A recording an agent starts doesn't touch the clipboard. ⇧⌘D copies `debug.md`.

## MCP server

`yapshot mcp` is an MCP server (Model Context Protocol, JSON-RPC over stdin and stdout, protocol
2025-06-18) for Claude Code, Codex, Cursor and Claude Desktop. It is local only: the agent starts
it as a child process on this Mac, and it opens no port and makes no network request.

```sh
yapshot mcp install                     # every client below
yapshot mcp install --client cursor     # or claude, codex, claude-desktop
yapshot mcp uninstall                   # takes the yapshot entry out again
```

| Client | What install does |
| --- | --- |
| Claude Code | Runs `claude mcp add --scope user yapshot -- <yapshot> mcp` when `claude` is on PATH |
| Codex | Adds `[mcp_servers.yapshot]` to `~/.codex/config.toml` |
| Cursor | Adds `mcpServers.yapshot` to `~/.cursor/mcp.json` |
| Claude Desktop | Adds `mcpServers.yapshot` to `~/Library/Application Support/Claude/claude_desktop_config.json` |

It touches only the `yapshot` entry, leaves one that is already there alone, replaces a `shotate`
entry (the old name) that runs this app's command, copies each file to
`<file>.yapshot-backup-<time>` before editing it, and prints what it did. **Connect to AI
Agents…** in Settings › Advanced does the same. Restart an open agent to pick it up.

| Tool | Arguments | Does |
| --- | --- | --- |
| `send_script` | `title`, `text` | Saves `<voice folder>/Scripts/<title>.md` and opens it in the teleprompter. Works with agent control off. If Yapshot isn't running, it saves and says so |
| `list_scripts` | | Name, modified date and word count of each script |
| `read_script` | `name` | The script's text |
| `delete_script` | `name` | Deletes it. Only a plain name in the Scripts folder: `../x` or `a/b` is refused |
| `list_voice_notes` | `limit` (20) | Newest first: name, file, path, date, duration, and `script` when read from one |
| `status` | | Running, agent control, voice and scripts folders |
| `capture` | `target` (screen, window, area, app), `app`, `window`, `title`, `rect`, `out` | A screenshot, as `yapshot capture` does. Needs agent control |

Voice notes and scripts are read from the folder directly, so those tools work without the app.
The teleprompter scrolls while a voice note records; when that note is saved, Yapshot writes the
script's name in its sidecar (`.meta/<file>.json`, `"script"`).

## How it works

`yapshot` is `Yapshot.app/Contents/MacOS/Yapshot --cli`. It posts a distributed notification with
the request, and the app writes its answer to
`~/Library/Application Support/Yapshot/agent/<id>.json`. Web pages can open `yapshot://` links but
can't post these notifications, which is why the agent commands aren't URLs. Any program running as
you can, though. Agent control being off by default stops accidental use; it doesn't stop a hostile
program running as you, which could also turn the setting on in the config file. The recording bar
always shows while a recording runs.

## Clipboard history on Mac

The first launch offers local history. Reopen **Clipboard History** in General settings.
Saving and sharing start off. If enabled, Yapshot checks for new single-item copies every
quarter second. It keeps the newest 10 by default, adjustable from 1 to 100. It skips
concealed, transient and autogenerated copies. Unmarked copies may contain sensitive data.

Text and image data up to 64 MiB live in the user's Application Support folder.
Media file entries refer to the originals. Moving a recording can make an entry unavailable.
Clearing history or switching saving off removes stored copies and leaves original files alone.

With both history sharing and **Let Agents Control Yapshot** on, use `yapshot history list`
for IDs, kinds and dates. `yapshot history get ID` returns a local path. Read saved text
as UTF-8. `yapshot history copy ID` restores an item to the clipboard without reordering
history. Turning sharing off stops API access. These switches do not isolate files from
other processes running as your Mac account.
