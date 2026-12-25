# 🎵 nvim-yt-player

<div align="center">

[![CI](https://github.com/sanjay-np/nvim-yt-player/actions/workflows/ci.yml/badge.svg)](https://github.com/sanjay-np/nvim-yt-player/actions)
![Neovim](https://img.shields.io/badge/Neovim-0.9%2B-blueviolet?logo=neovim&logoColor=white)
![Lua](https://img.shields.io/badge/Lua-Pure%20LuaJIT-blue?logo=lua&logoColor=white)
![License](https://img.shields.io/badge/License-MIT-green.svg)
![PRs Welcome](https://img.shields.io/badge/PRs-welcome-brightgreen.svg)

**A premium, lightweight, asynchronous YouTube music & audio player built directly inside Neovim.**  
*Powered by pure Lua, UNIX domain socket IPC, mpv, and yt-dlp. Zero external servers. Zero editor lag.*

</div>

---

## 📸 Screenshot

[![nvim-yt-player showing the record deck, visualizer, queue, and playback controls](docs/media-player.png)](docs/media-player.png)

*Rendered preview with sample tracks. Click the image to view it at full size.*

The player opens as a framed terminal music station: an animated record deck, a live visualizer, a formatted queue table with artist and duration columns, and a persistent transport bar. Mint, cyan, and amber accents distinguish playback state, metadata, and controls. All player backgrounds are transparent (including panels, tabs, selections, borders, and search input) so your terminal and editor transparency show through cleanly.

---

## 💡 Why nvim-yt-player?

- 🚀 **Save 1.5GB+ RAM**: Stop keeping memory-hungry browser tabs open just to listen to study or coding music in the background.
- ⚡ **Zero-Freeze Asynchronous IPC**: Communicates directly with a background `mpv` process over a local UNIX domain socket. Stream extraction and playback never block your editor or drop keystrokes.
- ⏩ **Optional SponsorBlock**: Set `sponsorblock = true` to skip sponsor segments, intros, outros, self-promos, and non-music sections so your focus remains uninterrupted (uses `curl`).
- ⏭️ **Short Gaps Between Tracks**: The next track is looked up while the current one plays, so it starts in under a second instead of several. See [Gaps between tracks](#gaps-between-tracks).
- 📻 **Endless Autoplay Radio**: When the last track starts, Radio queues recommendations from YouTube Mix. If the Mix has no new videos, Radio searches by title and, when available, channel name. It prioritizes results from the same channel and skips videos already in the queue or play history.
- 👥 **Multi-Instance Sync**: Open Neovim across multiple tmux panes or terminals. They all share one background `mpv`: an instance that finds a player already running attaches to it instead of starting a second one. Radio on/off and the sleep timer apply to all of them (needs mpv 0.36+).
- 🎧 **Keep Playing After Exit** *(optional)*: Set `keep_playing = true` and the music goes on when you close your last Neovim. The next one you open takes over again. See [Keep playing after exit](#keep-playing-after-exit).
- 🎛️ **Playback dependencies**: The Lua plugin uses `mpv` and `yt-dlp` for playback. Optional features use `curl` and FFmpeg.

---

## ✨ Features

- **🎨 Terminal Media Station (`:YT`)**:
  - Opens the **TUI Music Station & Unified Hub** (inspired by `cmus` and `ncmpcpp`) featuring an animated vinyl deck, interactive progress bar, live music visualizer, structured queue table, and persistent transport bar.
  - Tabbed interface across **Deck**, **Search**, **Queue**, **Playlists**, and **History**. Reopening with `:YT` always opens the main **Deck** tab by default and starts with a clean search prompt.
  - Display YouTube thumbnails in the Deck and for the selected result in Search. See [Cover artwork](#cover-artwork).
- **🪟 Compact Player Layouts**:
  - `:YT mini` — Toggles a floating **Mini HUD** in the top-right corner with the current track’s cover art, playback progress, visualizer, and next-track preview.
  - `:YT player` — Toggles a docked sidebar panel with the same deck and framed queue.
- **🔍 YouTube Search with Instant Preview (`:YT search`)**:
  - Search YouTube directly from Neovim. Browse titles, channels, and track durations. Track Details shows the selected video's publication date when available. Play immediately (`<CR>`), play next (`P`), append to queue (`a`), save to playlist (`s`), or paginate for more results (`L`).
- **📺 More From a Channel (`C`)**:
  - Press `C` on any track, in any tab, to list its channel's videos, newest first. Play, queue, or save them like search results, and load more with `L`. `:YT channel` does the same for the current track.
- **📝 Interactive Table Queue Editor (`:YT queue_edit`)**:
  - Reorder tracks interactively with `J`/`K`, play one next with `P`, remove with `dd` (undo with `u`), or shuffle the entire queue with `S`. Save the whole queue as a playlist with `W`. Currently playing track is highlighted in bold green.
- **📁 Master-Detail Playlists Manager (`:YT playlists`)**:
  - Browse local playlists and their tracks across two panes (or toggle with `Tab`). Create (`N`), rename (`r`), play (`<CR>`), queue (`a`), reorder tracks (`J`/`K`), or remove tracks/playlists (`dd`, undo with `u`).
- **🕐 Play History Timeline (`:YT history`)**:
  - Persistent timeline with relative timestamps (`5m ago`, `2h ago`), instant replay, and one-key queueing. Clear history anytime with `:YT history clear` (or `:YT history_clear`).
- **🎵 Rapid Playlist Ingestion (`:YT queue_playlist`)**:
  - Ingest and parse entire YouTube playlists (100+ tracks) asynchronously in the background. Playback starts right away if nothing is playing. To keep an imported playlist, save the queue with `W` or `:YT queue_save`.
- **📖 Chapters**:
  - Long mixes, albums, and podcasts show the current chapter and mark each one on the timeline. Jump with `[` and `]`, or press `c` for the list.
- **🔎 Filter Long Lists (`f`)**:
  - Narrow down the queue, playlists, or history by title and artist while you type.
- **💾 Session Resume (`:YT resume`)**:
  - The queue, current track, position, volume, speed, and repeat mode are saved while you listen, so `:YT resume` also works after a crash or restart. See [Resuming a session](#resuming-a-session).
- **📌 Remembers Your Place**:
  - Mixes, podcasts, and other tracks of 20 minutes or more continue where you left them the next time you play them. See [Long tracks](#long-tracks).
- **🔉 Even Volume** *(optional)*:
  - Play quiet and loud uploads equally loud. Press `e`, or set `even_volume = true`. See [Even volume](#even-volume).
- **😴 Sleep Timer (`:YT sleep 30m`)**:
  - Pause (or stop) playback after a delay (`30`, `30m`, `1h`, `1h30m`, `90s`, or `cancel`). The countdown appears in the Hub transport bar. Set `sleep.action = "stop"` to stop instead of pause. The timer still fires if you close the Neovim that set it, as long as the music goes on.
- **✨ Adaptive Themes & Icons**:
  - Fully transparent background support with auto-adaptive palette matching your colorscheme. Supports both Unicode icons and Nerd Font icons (auto-detected via `vim.g.have_nerd_font` or configured explicitly).
- **📊 Statusline & Lualine Integration**:
  - Real-time status reporting with track titles, artists, volume, speed, playback state, and animated progress bars.

---

## 📦 Requirements

Before installing, ensure the following tools are available in your system `PATH`:
- **Neovim** 0.9+
- **mpv** (compiled with Lua support, enabled by default in most distribution packages)
- **yt-dlp**, reasonably up to date
- **A JavaScript runtime** for `yt-dlp`, which recent versions need for YouTube. [Deno](https://deno.com) works without setup; others must be enabled in your yt-dlp config (for example `--js-runtimes node`).
- **curl** *(optional)* is required for SponsorBlock and used for direct thumbnail downloads when available. Without it, the player fetches thumbnails through `yt-dlp`.

### Installing `mpv` and `yt-dlp`

#### macOS (Homebrew)

```bash
brew install mpv yt-dlp
```

#### Linux

- **Ubuntu / Debian**:
  ```bash
  sudo apt update
  sudo apt install mpv yt-dlp
  ```
  *(Note: If your distribution repository has an outdated `yt-dlp`, you can install the latest release via `pipx install yt-dlp` or direct binary download).*

- **Arch Linux / Manjaro**:
  ```bash
  sudo pacman -S mpv yt-dlp
  ```

- **Fedora / RHEL**:
  ```bash
  sudo dnf install mpv yt-dlp
  ```

- **openSUSE**:
  ```bash
  sudo zypper install mpv yt-dlp
  ```

- **Alpine Linux**:
  ```bash
  sudo apk add mpv yt-dlp
  ```

---

## 🔧 Installation

Install using your preferred package manager:

### `vim.pack` (Neovim Native Package Manager)

```lua
vim.pack.add({
  { src = "https://github.com/sanjay-np/nvim-yt-player" },
  { src = "https://github.com/nvim-lualine/lualine.nvim" }, -- optional, for statusline component
})

require("yt-player").setup({
  -- your configuration overrides here (see Configuration section)
})
```

### [lazy.nvim](https://github.com/folke/lazy.nvim)

```lua
{
  "sanjay-np/nvim-yt-player",
  dependencies = { "nvim-lualine/lualine.nvim" }, -- optional, for statusline component
  config = function()
    require("yt-player").setup({
      -- your configuration overrides here (see Configuration section)
    })
  end,
}
```

### [packer.nvim](https://github.com/wbthomason/packer.nvim)

```lua
use {
  "sanjay-np/nvim-yt-player",
  requires = { "nvim-lualine/lualine.nvim" }, -- optional
  config = function()
    require("yt-player").setup()
  end,
}
```

### [vim-plug](https://github.com/junegunn/vim-plug)

```vim
Plug 'sanjay-np/nvim-yt-player'
Plug 'nvim-lualine/lualine.nvim' " optional

" In your configuration:
lua require('yt-player').setup()
```

---

## 🚀 Quick Start

1. **Play a track or search query directly**:
   ```vim
   :YT play https://www.youtube.com/watch?v=dQw4w9WgXcQ
   " Or search directly by name:
   :YT play lofi hip hop beats
   ```

2. **Open the Unified Music Hub**:
   ```vim
   :YT
   ```

3. **Search for songs inside the Hub**:
   ```vim
   :YT search lofi chill
   ```

---

## ⌨️ Keymaps & Shortcuts

### Hub Navigation (`:YT`)

When inside the unified Hub window, navigate and control playback with the following keys:

| Key | Action |
|:---|:---|
| `1` – `5` | Switch tab directly: **Deck** (`1`), **Search** (`2`), **Queue** (`3`), **Playlists** (`4`), **History** (`5`) |
| `Tab` / `Shift-Tab` | Cycle tabs forward / backward (or switch between playlist list and track list on Playlists tab) |
| `j` / `k` or `↓` / `↑` | Move selection down / up |
| `gg` / `G` | Jump to first / last item |
| `f` | Filter the queue, playlists, playlist tracks, or history while you type. `Enter` returns to the list, `Esc` clears the filter |
| `Ctrl-d` / `Ctrl-u` | Scroll half-page down / up |
| `Enter` (`<CR>`) | Contextual play: play selected track, execute search, or play entire playlist |
| `Space` / `p` | Toggle play / pause |
| `n` / `b` | Skip to next / previous track in queue |
| `+` / `-` | Volume up / down (±5%) |
| `m` | Toggle mute |
| `e` | Toggle even volume |
| `>` / `<` | Speed up / down (±0.25x) |
| `h` / `l` | Seek ±5s (relative) / switch playlist pane |
| `0` | Start the track over |
| `[` / `]` | Previous / next chapter (of tracks that have chapters) |
| `c` | Choose a chapter from a list |
| `/` or `i` | Focus YouTube search input (switches to Search tab) |
| `a` / `A` / `<C-a>` | Contextual queue: queue search result, playlist track, or history item; save active queue track |
| `P` | Play the selection right after the current track (search result, history item, playlist track, whole playlist, or queue track) |
| `s` | Save selected track to a local playlist |
| `C` | List more videos from the selected track's channel (in the Search tab) |
| `W` | Save the whole queue as a playlist (Deck and Queue tabs). Choosing an existing playlist adds only the tracks it doesn't have |
| `dd` | Remove a track from the queue or a playlist / delete playlist (with confirmation) |
| `u` | Undo `dd`, one removal at a time. Works per tab: the queue on Deck and Queue, playlists on Playlists |
| `J` / `K` | Move selected track down / up in the queue or a playlist |
| `S` | Shuffle queue |
| `L` | Load more search results or channel videos (pagination) |
| `N` | Create a new playlist (Playlists tab) |
| `r` | Toggle autoplay radio mode (on Playlists tab: rename selected playlist) |
| `R` | Cycle repeat mode (**Track** 🔂 → **Queue** 🔁 → **Off**) |
| `v` | Cycle visualizer style (`wave` → `bars` → `dots` → `none`) |
| `?` | Toggle shortcuts cheatsheet overlay |
| `q` / `<Esc>` | Close Hub (`<Esc>` first clears a filter) |

#### Search Input Prompt (Tab 2)
When typing inside the embedded search bar:
- `Enter` (`<CR>` in normal or insert mode): Submit search query
- `↓` / `<C-j>` / `<Tab>` / `j`: Move focus to search results
- `<Esc>`: Return to normal mode
- `q`: Close Hub

---

### Mini HUD (`:YT mini`) & Sidebar (`:YT player`) Controls

When either the docked side-panel (`:YT player`) or floating window (`:YT mini`) is focused:

| Keymap | Action |
|:---:|:---|
| `Space` / `t` | **Toggle** play / pause |
| `p` / `s` | **Play** / **Pause** explicitly |
| `n` / `b` | **Next** / **Previous** track |
| `+` / `-` | **Volume** ±5% |
| `m` | **Mute** toggle |
| `e` | **Even volume** toggle |
| `>` / `<` | **Speed** ±0.25x |
| `l` / `h` | **Seek** ±5s (relative) |
| `L` / `H` | **Seek** ±30s (relative) |
| `[` / `]` | Previous / next **chapter** |
| `c` | Choose a **chapter** from a list |
| `0` to `9` | **Seek** to percentage (`0%` to `90%` of track) |
| `G` | **Seek** to 100% (ends current track) |
| `r` | **Toggle** autoplay radio mode |
| `R` | Cycle repeat mode (**Track** 🔂 → **Queue** 🔁 → **Off**) |
| `q` / `<Esc>` | **Close** player window |

---

## 📋 Command Reference

All commands are available under the master `:YT` command with tab completion:

| Command | Description |
|:---|:---|
| `:YT` | Open / toggle the Unified Hub (defaults to Deck tab, Tab 1) |
| `:YT play [url or query]` | Play a URL or search query, or resume paused playback |
| `:YT pause` | Pause playback |
| `:YT toggle` | Toggle play / pause |
| `:YT stop` | Stop playback and clear the queue |
| `:YT next` / `:YT prev` | Skip to next / previous track in queue |
| `:YT seek <seconds or MM:SS>` | Seek to absolute position (e.g. `:YT seek 90` or `:YT seek 1:30`) |
| `:YT seek_rel <±seconds>` | Seek relative position (e.g. `:YT seek_rel -10` or `:YT seek_rel 30`) |
| `:YT chapter [next\|prev\|number]` | Go to another chapter of the current track. Without an argument, choose from a list |
| `:YT volume <0-100>` | Set playback volume |
| `:YT vol_up` / `:YT vol_down` | Increase / decrease volume by 5% |
| `:YT mute` | Toggle mute state |
| `:YT even_volume [on\|off\|toggle]` | Play quiet and loud tracks [equally loud](#even-volume) (OFF by default) |
| `:YT speed [value]` | Set or inspect speed (e.g. `:YT speed 1.25`, `:YT speed up`, `:YT speed +0.1`) |
| `:YT shuffle` | Shuffle active queue |
| `:YT repeat_toggle` | Cycle repeat mode (Track → Queue → Off), just like `R` |
| `:YT radio [on\|off\|toggle]` | Toggle or set autoplay radio mode (ON by default) |
| `:YT player` | Toggle docked player sidebar panel |
| `:YT mini` | Toggle top-right floating Mini HUD |
| `:YT search [query]` | Open search tab inside the Hub (with optional query) |
| `:YT channel` | List more videos from the current track's channel |
| `:YT queue <url or query>` | Append a track to the active queue |
| `:YT play_next <url or query>` | Play a URL or search query right after the current track |
| `:YT queue_save [name]` | Save the whole queue as a playlist, or add its new tracks to an existing one. Without a name, choose from a list |
| `:YT queue_edit` | Open interactive queue editor inside the Hub (Tab 3) |
| `:YT queue_playlist <url>` | Parse and append an entire YouTube playlist |
| `:YT playlists [name]` | Open the playlist manager (Tab 4). `:YT playlists Late Night` selects **Late Night** without starting playback. |
| `:YT history` | Open play history timeline inside the Hub (Tab 5) |
| `:YT history clear` / `:YT history_clear` | Clear saved play history, including your place in long tracks |
| `:YT resume` | Restore the last queue, track, position, volume, speed, and repeat mode. While something is playing, [switch to the queue from before](#resuming-a-session) |
| `:YT sleep [duration\|cancel]` | Pause playback after a delay (`30`, `30m`, `1h`, `1h30m`, `90s`). No argument reports the time left; `cancel` clears the timer |

---

## ⚙️ Configuration

Default configuration options:

```lua
require("yt-player").setup({
  ui = {
    nerd_fonts = "auto", -- true, false, or "auto" (respects vim.g.have_nerd_font; otherwise Unicode)
    theme = "auto",      -- "auto" follows your editor background; "light" or "dark" to force one
    border = "rounded",  -- "rounded", "single", "double", "solid", "none"
    visualizer = "wave", -- "wave", "bars", "dots", "none"
    cover_art = true,     -- false to disable artwork in the Deck, mini player, and Search
    mini = {
      position = "top_right", -- "top_right", "bottom_right", "center"
      width = 54,
    },
  },

  statusline = {
    enabled = true,
    format = "{icon} {title} - {artist} [{position}/{duration}]",
    icon_playing = "▶",
    icon_paused = "⏸",
    truncate_title = 30,
    progress_width = 10,
  },

  search = {
    limit = 10, -- number of search results to fetch per page
  },

  notifications = {
    enabled = true,
    notify_on_track_change = true, -- notify when a new song starts playing
    format = "▶ {title} - {artist}",
    icon_playing = "▶",
    timeout = 3000, -- ms; honoured by notification UIs such as nvim-notify and snacks.nvim
  },

  player = {
    queue_display_limit = 10, -- upcoming tracks shown in player layouts
  },

  keymaps = {
    enabled = false, -- set to true to enable global keymaps
    prefix = "<leader>y",
    play = "p",
    pause = "s",
    toggle = "t",
    next = "n",
    prev = "b",
    mute = "m",
    volume_up = "+",
    volume_down = "-",
    seek_forward = "f",
    seek_backward = "r",
    speed_up = ">",
    speed_down = "<",
  },

  radio = {
    enabled = true, -- autoplay radio enabled by default
    limit = 5,      -- maximum new tracks to queue when the last track starts
  },

  youtube = {
    -- Leave empty to let yt-dlp choose the playback clients.
    player_client = "",
    -- Browser whose YouTube login to use, e.g. "firefox" or "chrome:Profile 1".
    -- Empty: stay signed out. Read "YouTube login" below before using it.
    cookies_from_browser = "",
  },

  keep_playing = false, -- true: the music goes on after you close the last Neovim

  remember_position = 20, -- continue tracks of at least this many minutes where you left them; false: never

  prefetch = true, -- look up the next track early, for a shorter gap; false: only when it is due

  even_volume = false, -- true: play quiet and loud tracks equally loud

  sponsorblock = false, -- true: skip sponsor, intro, outro, self-promo, and non-music segments (needs curl)

  sleep = {
    -- What `:YT sleep` does when the timer fires: "pause" (default) or "stop".
    action = "pause",
  },
})
```

### Resuming a session

`:YT resume` brings back the last queue and continues where you left off. There is nothing to turn on:

- Changes to the queue are saved within about 5 seconds, and the position about every 30 seconds.
- After `:YT stop` or a finished queue, `:YT resume` brings that queue back. A finished one starts from its first track.
- While something is playing, `:YT resume` switches to the queue saved before the current `mpv` started. Run it again to switch back.
- If tracks can't be loaded, for example offline, your saved place is kept.

### Long tracks

Tracks of 20 minutes or more continue where you left them, however you play them again: from the history, a search, a playlist, or the queue.

- To start over, press `0` in the Hub or run `:YT seek 0`.
- Once you reach the last minute, the track starts from the beginning next time.
- The first minute doesn't count, so you can start over for a moment without losing your place.
- A link to a certain moment (`&t=90s`) starts at that moment.
- The places in the last 200 tracks are kept. `:YT history clear` forgets them.
- Set `remember_position` to another number of minutes, or to `false` to turn this off.

### Gaps between tracks

`mpv` asks `yt-dlp` for a track's stream only when the track is due, which means several seconds of silence. So the plugin looks up the next track about 5 seconds after the current one starts:

- The next track usually starts in under a second, also when you skip to it with `n`.
- If you change what plays next, the new track is looked up once you leave the queue alone for 5 seconds.
- It runs inside `mpv`, so it also works with [no Neovim open](#keep-playing-after-exit).
- It works for YouTube links. If your own `mpv` configuration sets a `ytdl_path`, the plugin leaves it alone and doesn't look ahead.
- Set `prefetch = false` to turn it off. That takes effect the next time `mpv` starts.

### Even volume

Some uploads are much quieter than others. With even volume on, they all play at about the level YouTube itself aims for (-14 LUFS). Quiet and loud parts within a song stay apart.

- Press `e` in the Hub or a player, or run `:YT even_volume`. The Deck shows `EVEN` next to the volume.
- That lasts for this session. To always start with it, set `even_volume = true`.
- It applies to every Neovim that shares the player.
- It needs an `mpv` whose FFmpeg has the `loudnorm` filter. Without it, you get a message and tracks play as usual.

### Keep playing after exit

By default, `mpv` quits when you close the last Neovim. With `keep_playing = true` it plays on:

- The next Neovim you open connects to it and shows the same queue. If you lazy-load the plugin, it connects on your first `:YT` command.
- `mpv` exits by itself at the end of the queue. Radio needs an open Neovim to add tracks, so it can't extend the queue until you open one.
- A running sleep timer still fires.
- Tracks that start while no Neovim is open aren't added to the history, and your place in long tracks isn't updated.
- To end the music with Neovim, pause or stop it before you close the last one. `:YT resume` still brings a paused queue back.

### YouTube login

Some tracks only play when you're signed in: age-restricted videos, private playlists, or any video when YouTube asks to "confirm you're not a bot". `yt-dlp` can use the login from your browser:

```lua
require("yt-player").setup({
  youtube = { cookies_from_browser = "firefox" },
})
```

The value is passed to yt-dlp's `--cookies-from-browser`, so `"chrome:Profile 1"` selects a browser profile. Supported browsers include Firefox, Chrome, Chromium, Brave, Edge, Opera, Vivaldi, and Safari. Your system may ask you to allow access to the browser's data.

> [!WARNING]
> YouTube can ban accounts that are used with yt-dlp, temporarily or permanently. [yt-dlp recommends](https://github.com/yt-dlp/yt-dlp/wiki/Extractors) using an account only when necessary, or a throwaway one.

For that reason the login is only used to play tracks and to import playlists. Search and radio stay signed out. The setting takes effect when the plugin starts a new `mpv` process.

### Cover artwork

With Neovim 0.12+, FFmpeg, and `termguicolors`, the player displays YouTube thumbnails as PNGs in Ghostty 1.4+ and Kitty 0.31+. Artwork appears in Now Playing, the mini player (`:YT mini`), and Search Track Details when there is room. The mini player shows the current track’s cover at widths of 46 columns or more. Inside tmux the player enables graphics passthrough for the active Neovim pane if needed and restores the pane's previous setting when Neovim exits. It uses colored cells when native graphics are unavailable. [Kitty graphics protocol](https://sw.kovidgoyal.net/kitty/graphics-protocol/#relative-placements)

Thumbnails are downloaded in the background and cached under `stdpath("cache")/nvim-yt-player/artwork`. The Deck, mini player, and Search share the cache. The Deck and mini player show a record while the cover loads or when artwork is unavailable. image.nvim remains available as an optional renderer. [image.nvim setup](https://github.com/3rd/image.nvim#installation)

---

## 📊 Statusline & Notifications

### Statusline Placeholders
Customize `statusline.format` with these placeholders:
- `{icon}` — Play/Pause status icon (`▶` / `⏸`)
- `{title}` — Current track title (truncated per config)
- `{artist}` — Channel / uploader name
- `{album}` — Album name (if available)
- `{position}` — Current playback position (e.g. `2:45`)
- `{duration}` — Total track duration (e.g. `4:10`)
- `{progress}` — Graphical progress bar (e.g. `▓▓▓░░░░░░░`)
- `{chapter}` — Current chapter's title, empty if the track has no chapters
- `{volume}` — Volume percentage (`0`–`100`)
- `{speed}` — Speed multiplier, shown only when not `1x` (e.g. `1.25x`)
- `{radio}` — Autoplay radio status icon (`📻` when enabled)

### Notification Placeholders
Customize `notifications.format` with:
- `{icon}` — Play icon (`notifications.icon_playing`)
- `{title}` — Track title
- `{artist}` — Channel name (when unknown, it is dropped along with the separator before it)

One notification is shown per track, once its real title is known.

### Lualine Integration
Add `yt-player` directly into any lualine section:

```lua
require("lualine").setup({
  sections = {
    lualine_x = { "yt-player" },
  },
})
```

---

## 🎨 Highlight Groups

All UI surfaces use transparent backgrounds (`bg = "NONE"`) by default. You can easily customize any element to match your theme:

```lua
-- Surface & Borders
vim.api.nvim_set_hl(0, "YtPlayerNormal",      { fg = "#d9e2ef" })
vim.api.nvim_set_hl(0, "YtPlayerBorder",      { fg = "#60758d" })
vim.api.nvim_set_hl(0, "YtPlayerFrame",       { fg = "#60758d" })
vim.api.nvim_set_hl(0, "YtPlayerTitle",       { fg = "#8ee3b5", bold = true })
vim.api.nvim_set_hl(0, "YtPlayerFooter",      { fg = "#8594a8" })

-- Tabs & Badges
vim.api.nvim_set_hl(0, "YtPlayerTabActive",   { fg = "#8ee3b5", bold = true, underline = true })
vim.api.nvim_set_hl(0, "YtPlayerTabInactive", { fg = "#8594a8" })
vim.api.nvim_set_hl(0, "YtPlayerKeyHint",     { fg = "#81cce5" })

-- Playback & Progress
vim.api.nvim_set_hl(0, "YtPlayerPlaying",     { fg = "#8ee3b5", bold = true })
vim.api.nvim_set_hl(0, "YtPlayerSelected",    { fg = "#8ee3b5", bold = true })
vim.api.nvim_set_hl(0, "YtPlayerProgress",    { fg = "#8ee3b5", bold = true })
vim.api.nvim_set_hl(0, "YtPlayerProgressBg",  { fg = "#60758d" })
vim.api.nvim_set_hl(0, "YtPlayerVolume",      { fg = "#81cce5" })
vim.api.nvim_set_hl(0, "YtPlayerSpeed",       { fg = "#ecc48d" })
vim.api.nvim_set_hl(0, "YtPlayerRadio",       { fg = "#ecc48d" })

-- Track Metadata
vim.api.nvim_set_hl(0, "YtPlayerTitleText",   { fg = "#d9e2ef", bold = true })
vim.api.nvim_set_hl(0, "YtPlayerArtist",      { fg = "#81cce5" })
vim.api.nvim_set_hl(0, "YtPlayerDuration",    { fg = "#81cce5" })
vim.api.nvim_set_hl(0, "YtPlayerMuted",       { fg = "#8594a8" })
```

---

## 🏗️ Architecture

```
Neovim (Lua) ── UNIX Domain Socket ──➔ mpv ──➔ yt-dlp ──➔ YouTube Stream
```

1. **Client / Daemon Architecture**: Neovim spawns a detached, headless background `mpv` process with IPC enabled over a local UNIX domain socket.
2. **Multi-Instance Registry**: All Neovim instances share one `mpv` through a socket at `stdpath("cache")/nvim-yt-player/ipc.sock`. An instance that finds a player listening there attaches to it rather than spawning another. A client registry tracks the open instances: playback continues while any of them is running, and `mpv` is shut down when the last one exits (unless `keep_playing` is on).
3. **Looking Ahead**: A small script inside `mpv` looks up the next track. `mpv` then gets the result from a stand-in for `yt-dlp`, which runs the real one for everything else. Both are in `stdpath("cache")/nvim-yt-player/prefetch`.
4. **Zero UI Blocking**: All network operations, JSON parsing, and metadata fetching (`yt-dlp`) execute asynchronously using `vim.uv` (libuv) child processes and pipes.

---

## 🔧 Troubleshooting

- **Something isn't working?**  
  Run `:checkhealth yt-player` first. It verifies Neovim, `mpv`, `yt-dlp` (including its age and JavaScript runtime), `curl`, `ffmpeg`, true-color support, artwork rendering, the mpv/IPC connection, and data files.

- **"Could not play …" or tracks skip instantly?**  
  The error message includes the reason given by `yt-dlp` or `mpv`. After three failures in a row, further errors are hidden until a track plays.

  By default, `youtube.player_client = ""` leaves playback client selection to yt-dlp. If YouTube returns HTTP 403, you can try an explicit client list. Results may vary. The setting takes effect when the plugin starts a new mpv process.
  ```lua
  require("yt-player").setup({
    youtube = { player_client = "android,tv_simply" },
  })
  ```

- **"Sign in to confirm …"?**  
  YouTube wants a login for this track. See [YouTube login](#youtube-login).

- **No audio playing?**  
  Verify that both `mpv` and `yt-dlp` can stream directly in your terminal:
  ```bash
  mpv --no-video "https://www.youtube.com/watch?v=dQw4w9WgXcQ"
  ```

- **Streams fail to load?**  
  Update `yt-dlp` to ensure you have the latest YouTube extractors:
  ```bash
  yt-dlp -U
  ```

- **mpv exited with error?**  
  Ensure `mpv` was compiled with Lua support. Most native distribution package managers (`brew`, `apt`, `pacman`) compile with Lua enabled by default.

- **SponsorBlock never skips anything?**  
  Check that `sponsorblock = true` is set and `curl` is on your `PATH`. Segments come from community submissions, so many music videos simply have none.

- **Warning that a history or playlists file was unreadable?**  
  This usually means the JSON was edited by hand and is no longer valid. The plugin moves the file aside to `<name>.json.corrupt-<timestamp>` in `stdpath("data")` instead of overwriting it. Fix the JSON in that backup and rename it back to restore your data.

---

## ❓ FAQ

**Q: Does this download videos to my computer?**  
A: No. It streams only the audio tracks in real-time, saving disk space and bandwidth.

**Q: Can multiple Neovim instances share playback?**  
A: Yes. Whichever instance starts playback runs a single background `mpv`, and the others share it. An instance opened after playback began attaches at startup. One that was already open attaches the first time you use `:YT` (or the Hub) in it. Attached instances show the same statusline and can control the player. Closing one instance doesn't stop the music while others are still open. Set `keep_playing = true` to keep it on even after the last one.

**Q: Does it work with private playlists?**  
A: Yes, private YouTube playlists can be imported with `:YT queue_playlist <url>` once you set up a [YouTube login](#youtube-login). Playlists created inside Neovim (`:YT playlists`) are stored locally as JSON in your Neovim data path (`stdpath('data')`).

---

## 🤝 Contributing

Contributions, issues, and feature requests are welcome!  
Check out our [Contributing Guidelines](CONTRIBUTING.md) to get started with local testing and development.

---

## 📄 License

Distributed under the MIT License. See [LICENSE](LICENSE) for more information.
