<div align="center">

# 🎵 nvim-yt-player

**Play YouTube music and audio in the background, without leaving Neovim.**

[![CI](https://github.com/sanjay-np/nvim-yt-player/actions/workflows/ci.yml/badge.svg)](https://github.com/sanjay-np/nvim-yt-player/actions)
![Neovim](https://img.shields.io/badge/Neovim-0.9%2B-blueviolet?logo=neovim&logoColor=white)
![Lua](https://img.shields.io/badge/Lua-Pure%20LuaJIT-blue?logo=lua&logoColor=white)
[![License](https://img.shields.io/badge/License-MIT-green.svg)](LICENSE)
[![PRs Welcome](https://img.shields.io/badge/PRs-welcome-brightgreen.svg)](CONTRIBUTING.md)

[Features](#features) •
[Requirements](#requirements) •
[Installation](#installation) •
[Quick start](#quick-start) •
[Keymaps](#keymaps) •
[Commands](#commands) •
[Configuration](#configuration) •
[Troubleshooting](#troubleshooting)

</div>

[![nvim-yt-player showing the record deck, visualizer, queue, and playback controls](docs/media-player.png)](docs/media-player.png)

<div align="center"><sub>Rendered preview with sample tracks. Click to view it at full size.</sub></div>

Search YouTube, build a queue, and keep playlists in a terminal music station. A background [mpv](https://mpv.io) process plays the audio and [yt-dlp](https://github.com/yt-dlp/yt-dlp) finds it, both asynchronously, so your editor stays responsive. There is no browser tab to keep open and no server to run.

## Features

**Find something to play**

- **Search** YouTube by name, with title, channel, duration, and publication date when available.
- **Browse a channel** with `C` on any track to list its videos, newest first.
- **Import YouTube playlists** of 100+ tracks in the background while the first one plays.
- **[Autoplay radio](#autoplay-radio)** adds recommendations when the last track in the queue starts.

**Organize it**

- **Edit the queue**: reorder, play next, shuffle, remove, and undo.
- **Keep local playlists**, or save the whole queue as one.
- **Replay from your history**, and filter any long list as you type.

**Listen without interruptions**

- **[Short gaps](#gaps-between-tracks)**: the next track usually starts in under a second.
- **[Session resume](#resuming-a-session)** brings back the queue and position, even after a crash.
- **[Long tracks](#long-tracks)** such as mixes and podcasts continue where you left them.
- **Chapters** are marked on the timeline, and you can jump between them.
- **[Sleep timer](#sleep-timer)**, **[even volume](#even-volume)**, and **[SponsorBlock](#sponsorblock)** when you want them.

**Fits your setup**

- **Three layouts**: the full Hub, a docked sidebar, and a floating mini player.
- **[One player for every Neovim](#sharing-one-player)** across tmux panes and terminals. It can also [keep playing](#keep-playing-after-exit) after you close the last one.
- **[Cover artwork](#cover-artwork)** in the terminal, with an animated record when there is none.
- **Transparent backgrounds** and colors that follow a light or dark colorscheme, with Unicode or Nerd Font icons.
- **[Statusline](#statusline)** text for lualine or your own statusline.

## Requirements

| | Needed for |
|:---|:---|
| **Neovim** 0.9+ | Everything. Native cover images need 0.12+ |
| **mpv** with Lua support | Playback. Most packages include Lua support |
| **yt-dlp**, reasonably up to date | Search and playback |
| **A JavaScript runtime** for yt-dlp | YouTube, with recent yt-dlp versions. [Deno](https://deno.com) works without setup. Others must be enabled in your yt-dlp config (for example `--js-runtimes node`) |
| **FFmpeg** *(optional)* | [Cover artwork](#cover-artwork) |
| **curl** *(optional)* | [SponsorBlock](#sponsorblock). Also downloads thumbnails, which otherwise go through yt-dlp |

The plugin is tested on Linux and macOS.

Install mpv and yt-dlp with your package manager:

| System | Command |
|:---|:---|
| macOS (Homebrew) | `brew install mpv yt-dlp` |
| Ubuntu / Debian | `sudo apt update && sudo apt install mpv yt-dlp` |
| Arch / Manjaro | `sudo pacman -S mpv yt-dlp` |
| Fedora / RHEL | `sudo dnf install mpv yt-dlp` |
| openSUSE | `sudo zypper install mpv yt-dlp` |
| Alpine | `sudo apk add mpv yt-dlp` |

> [!TIP]
> YouTube changes often, and an old yt-dlp is the most common reason tracks don't play. If your distribution's version is outdated, install the latest one with `pipx install yt-dlp`.

## Installation

The lualine dependency in these examples is optional. You only need it for the [lualine component](#statusline).

### [lazy.nvim](https://github.com/folke/lazy.nvim)

```lua
{
  "sanjay-np/nvim-yt-player",
  dependencies = { "nvim-lualine/lualine.nvim" }, -- optional
  config = function()
    require("yt-player").setup({
      -- your overrides, see Configuration
    })
  end,
}
```

To load the plugin only when you first use it, add `cmd = "YT"`. It then connects to a player that is already running on your first `:YT` command instead of at startup. Leave it out if you use the lualine component.

### `vim.pack` (built into Neovim 0.12+)

```lua
vim.pack.add({
  { src = "https://github.com/sanjay-np/nvim-yt-player" },
  { src = "https://github.com/nvim-lualine/lualine.nvim" }, -- optional
})

require("yt-player").setup({
  -- your overrides, see Configuration
})
```

<details>
<summary><b>packer.nvim</b></summary>

```lua
use {
  "sanjay-np/nvim-yt-player",
  requires = { "nvim-lualine/lualine.nvim" }, -- optional
  config = function()
    require("yt-player").setup()
  end,
}
```

</details>

<details>
<summary><b>vim-plug</b></summary>

```vim
Plug 'sanjay-np/nvim-yt-player'
Plug 'nvim-lualine/lualine.nvim' " optional

" After plug#end():
lua require('yt-player').setup()
```

</details>

Then run `:checkhealth yt-player` to check that everything is in place.

## Quick start

1. Play something by name or URL:

   ```vim
   :YT play lofi hip hop beats
   :YT play https://www.youtube.com/watch?v=dQw4w9WgXcQ
   ```

2. Open the Hub with `:YT`. Close it with `q`, and the music goes on.
3. Press `/` to search. In the results, `Enter` plays a track, `a` adds it to the queue, and `P` plays it next.
4. Press `?` for all shortcuts.

Next time, `:YT resume` picks up where you left off.

## Keymaps

### Hub

These work inside the Hub (`:YT`). Its five tabs are **Deck**, **Search**, **Queue**, **Playlists**, and **History**.

**Navigation**

| Key | Action |
|:---|:---|
| `1` – `5` | Go to a tab |
| `Tab` / `Shift-Tab` | Next / previous tab. On Playlists, first switches between the playlists and their tracks |
| `j` / `k` or `↓` / `↑` | Move the selection |
| `Ctrl-d` / `Ctrl-u` | Move half a page down / up |
| `gg` / `G` | First / last item |
| `/` or `i` | Search YouTube |
| `f` | Filter the queue, playlists, playlist tracks, or history by title and artist. `Enter` returns to the list, `Esc` clears the filter |
| `?` | Show or hide the shortcuts |
| `q` / `Esc` | Close the Hub (`Esc` first clears a filter) |

**Playback**

| Key | Action |
|:---|:---|
| `Space` / `p` | Play / pause |
| `n` / `b` | Next / previous track |
| `h` / `l` | Seek 5 seconds back / forward. On Playlists, switch panes |
| `0` | Start the track over |
| `[` / `]` | Previous / next chapter |
| `c` | Choose a chapter from a list |
| `+` / `-` | Volume up / down by 5% |
| `m` | Mute |
| `e` | [Even volume](#even-volume) on / off |
| `>` / `<` | Speed up / down by 0.25x |
| `R` | Cycle repeat: track → queue → off |
| `r` | [Radio](#autoplay-radio) on / off. On Playlists, rename the playlist |
| `v` | Cycle the visualizer: wave → bars → dots → none |

**Selected track or playlist**

| Key | Action |
|:---|:---|
| `Enter` | Play it |
| `P` | Play it right after the current track |
| `a` / `A` / `Ctrl-a` | Add it to the queue. On Deck and Queue, save the track to a playlist |
| `s` | Save the track to a playlist |
| `C` | List more videos from the track's channel |
| `dd` | Remove a track from the queue or a playlist, or delete a playlist (asks first) |
| `u` | Undo `dd`, one removal at a time. The queue and playlists each have their own undo |
| `J` / `K` | Move a track down / up in the queue or a playlist |

**Lists**

| Key | Action |
|:---|:---|
| `S` | Shuffle the queue (Deck and Queue) |
| `W` | Save the whole queue as a playlist (Deck and Queue). Choosing an existing playlist adds only the tracks it doesn't have |
| `L` | Load more search results or channel videos (Search) |
| `N` | Create a playlist (Playlists) |

In the search field, `Enter` searches, and `↓`, `Ctrl-j`, or `Tab` moves to the results.

### Sidebar and mini player

These work when the sidebar (`:YT player`) or mini player (`:YT mini`) is focused.

| Key | Action |
|:---|:---|
| `Space` / `t` | Play / pause |
| `p` / `s` | Play / pause explicitly |
| `n` / `b` | Next / previous track |
| `l` / `h` | Seek 5 seconds forward / back |
| `L` / `H` | Seek 30 seconds forward / back |
| `0` – `9` | Go to 0% – 90% of the track |
| `G` | Go to the end of the track |
| `[` / `]` | Previous / next chapter |
| `c` | Choose a chapter from a list |
| `+` / `-` | Volume up / down by 5% |
| `m` | Mute |
| `e` | [Even volume](#even-volume) on / off |
| `>` / `<` | Speed up / down by 0.25x |
| `r` | [Radio](#autoplay-radio) on / off |
| `R` | Cycle repeat: track → queue → off |
| `q` / `Esc` | Close the window |

### Global keymaps

To control playback from any buffer, set `keymaps = { enabled = true }`. The defaults are:

| Key | Action |
|:---|:---|
| `<leader>yt` | Play / pause |
| `<leader>yp` / `<leader>ys` | Play / pause explicitly |
| `<leader>yn` / `<leader>yb` | Next / previous track |
| `<leader>yf` / `<leader>yr` | Seek 10 seconds forward / back |
| `<leader>y+` / `<leader>y-` | Volume up / down by 5% |
| `<leader>ym` | Mute |
| `<leader>y>` / `<leader>y<` | Speed up / down by 0.25x |

You can change the prefix and each key in the [configuration](#configuration), or map any `:YT` command yourself:

```lua
vim.keymap.set("n", "<leader>yy", "<cmd>YT<cr>", { desc = "YT: Hub" })
vim.keymap.set("n", "<leader>yi", "<cmd>YT mini<cr>", { desc = "YT: Mini player" })
```

## Commands

Everything is under `:YT`, with tab completion.

**Windows**

| Command | Description |
|:---|:---|
| `:YT` | Open or close the Hub |
| `:YT player` | Open or close the docked sidebar |
| `:YT mini` | Open or close the floating mini player |
| `:YT search [query]` | Open Search, optionally with a query |
| `:YT channel` | List more videos from the current track's channel |
| `:YT queue_edit` | Open the queue |
| `:YT playlists [name]` | Open the playlists, optionally with one selected |
| `:YT history` | Open the play history |

**Playback**

| Command | Description |
|:---|:---|
| `:YT play [url or query]` | Play a URL or the first search result. Without an argument, resume paused playback |
| `:YT pause` / `:YT toggle` | Pause / toggle play and pause |
| `:YT stop` | Stop and clear the queue |
| `:YT next` / `:YT prev` | Next / previous track |
| `:YT seek <position>` | Go to a position in seconds or `MM:SS` (`:YT seek 90`, `:YT seek 1:30`) |
| `:YT seek_rel <±seconds>` | Seek from the current position (`:YT seek_rel -10`) |
| `:YT chapter [next\|prev\|number]` | Go to a chapter. Without an argument, choose from a list |
| `:YT speed [value]` | Set the speed from 0.25 to 3 (`1.25`), or change it (`up`, `down`, `+0.1`). Without an argument, show it |
| `:YT repeat_toggle` | Cycle repeat: track → queue → off |
| `:YT radio [on\|off\|toggle]` | Turn [autoplay radio](#autoplay-radio) on or off |
| `:YT resume` | [Restore the last session](#resuming-a-session) |
| `:YT sleep [duration\|cancel]` | Set, show, or cancel the [sleep timer](#sleep-timer) |

**Volume**

| Command | Description |
|:---|:---|
| `:YT volume <0-100>` | Set the volume |
| `:YT vol_up` / `:YT vol_down` | Volume up / down by 5% |
| `:YT mute` | Mute or unmute |
| `:YT even_volume [on\|off\|toggle]` | Turn [even volume](#even-volume) on or off |

**Queue and history**

| Command | Description |
|:---|:---|
| `:YT queue <url or query>` | Add a track to the end of the queue |
| `:YT play_next <url or query>` | Play a track right after the current one |
| `:YT queue_playlist <url>` | Add an entire YouTube playlist |
| `:YT queue_save [name]` | Save the queue as a playlist, or add its new tracks to an existing one. Without a name, choose from a list |
| `:YT shuffle` | Shuffle the queue |
| `:YT history clear` | Clear the play history and your [place in long tracks](#long-tracks). `:YT history_clear` does the same |

The same reference is available offline in `:help yt-player`.

## Configuration

`setup()` works without options. These are the defaults, so you only need to pass what you want to change:

```lua
require("yt-player").setup({
  ui = {
    nerd_fonts = "auto", -- true, false, or "auto" (follows vim.g.have_nerd_font)
    theme = "auto",      -- "auto" follows your editor background; "light" or "dark" to force one
    border = "rounded",  -- "rounded", "single", "double", "solid", "none"
    visualizer = "wave", -- "wave", "bars", "dots", "none"
    cover_art = true,    -- false: no artwork in the Deck, mini player, and Search
    mini = {
      position = "top_right", -- "top_right", "bottom_right", "center"
      width = 54,             -- cover art needs at least 46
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

  notifications = {
    enabled = true,
    notify_on_track_change = true, -- notify when a new track starts
    format = "▶ {title} - {artist}",
    icon_playing = "▶",
    timeout = 3000, -- ms; honoured by notification UIs such as nvim-notify and snacks.nvim
  },

  search = {
    limit = 10, -- results per page
  },

  player = {
    queue_display_limit = 10, -- upcoming tracks shown in the sidebar
  },

  keymaps = {
    enabled = false, -- true: enable the global keymaps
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
    enabled = true, -- add recommendations when the last track starts
    limit = 5,      -- how many at most
  },

  youtube = {
    -- Playback clients for yt-dlp. Empty: let yt-dlp choose.
    player_client = "",
    -- Browser whose YouTube login to use, e.g. "firefox" or "chrome:Profile 1".
    -- Empty: stay signed out. Read "YouTube login" below before using it.
    cookies_from_browser = "",
  },

  sleep = {
    action = "pause", -- what the sleep timer does: "pause" or "stop"
  },

  remember_position = 20, -- continue tracks of at least this many minutes where you left them; false: never
  prefetch = true,        -- look up the next track early, for a shorter gap; false: only when it is due
  keep_playing = false,   -- true: the music goes on after you close the last Neovim
  even_volume = false,    -- true: play quiet and loud tracks equally loud
  sponsorblock = false,   -- true: skip sponsor, intro, outro, self-promo, and non-music segments (needs curl)
})
```

### Autoplay radio

Radio is on by default. When the last track in the queue starts, it adds up to `radio.limit` recommendations from that track's YouTube Mix.

- If the Mix has nothing new, Radio searches by title and channel instead, and prefers results from the same channel.
- It skips videos that are already in the queue or your play history.
- Turn it off with `r`, `:YT radio off`, or `radio = { enabled = false }`.

### Resuming a session

`:YT resume` brings back the last queue, track, position, volume, speed, and repeat mode. There is nothing to turn on:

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

### Sleep timer

`:YT sleep 30m` pauses playback after 30 minutes. The Hub shows the time left.

- Durations can be `30` (minutes), `90s`, `45m`, `1h`, or `1h30m`.
- `:YT sleep` reports the time left, and `:YT sleep cancel` clears the timer.
- Set `sleep = { action = "stop" }` to stop playback instead of pausing it.
- The timer still fires if you close the Neovim that set it, as long as the music goes on.

### Even volume

Some uploads are much quieter than others. With even volume on, they all play at about the level YouTube itself aims for (-14 LUFS). Quiet and loud parts within a song stay apart.

- Press `e` in the Hub or a player, or run `:YT even_volume`. The Deck shows `EVEN` next to the volume.
- That lasts for this session. To always start with it, set `even_volume = true`.
- It applies to every Neovim that shares the player.
- It needs an `mpv` whose FFmpeg has the `loudnorm` filter. Without it, you get a message and tracks play as usual.

### SponsorBlock

Set `sponsorblock = true` to skip sponsor segments, intros, outros, self-promotion, and non-music sections. It needs `curl`. The segments are submitted by the [SponsorBlock](https://sponsor.ajay.app) community, so many videos have none.

### Sharing one player

All your Neovim instances share one background `mpv`, for example across tmux panes. They show the same queue and statusline, and each of them can control playback.

- A Neovim you open while music is playing connects at startup. One that was already open connects the first time you use `:YT` in it.
- Closing one doesn't stop the music while others are open.
- Radio and the sleep timer apply to all of them. This needs mpv 0.36+.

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

The Deck, the mini player, and the details of a search result show the video's thumbnail when there is room. How it looks depends on your setup:

| Your setup | What you see |
|:---|:---|
| Ghostty 1.4+ or Kitty 0.31+, with Neovim 0.12+, FFmpeg, and `termguicolors` | The image itself, through the [Kitty graphics protocol](https://sw.kovidgoyal.net/kitty/graphics-protocol/#relative-placements) |
| Another terminal, with FFmpeg and `termguicolors` | The image drawn with colored cells |
| Neither | An animated record in the Deck and mini player |

- **tmux**: the player turns on graphics passthrough for its pane if needed, and restores the previous setting when Neovim exits.
- **[image.nvim](https://github.com/3rd/image.nvim#installation)** works as an optional renderer.
- Thumbnails are downloaded in the background and [cached](#where-data-is-stored).
- Set `ui = { cover_art = false }` to turn artwork off.

### Statusline

With [lualine](https://github.com/nvim-lualine/lualine.nvim), add the `yt-player` component to any section:

```lua
require("lualine").setup({
  sections = {
    lualine_x = { "yt-player" },
  },
})
```

Without lualine, call `statusline()` from your own:

```lua
vim.o.statusline = [[%f %m%=%{v:lua.require("yt-player").statusline()} %l:%c]]
```

`statusline.format` accepts these placeholders:

| Placeholder | Shows |
|:---|:---|
| `{icon}` | Play or pause icon |
| `{title}` | Track title, shortened to `truncate_title` |
| `{artist}` | Channel or uploader |
| `{album}` | Album, if available |
| `{chapter}` | Current chapter's title, empty if the track has no chapters |
| `{position}` / `{duration}` | Times such as `2:45` and `4:10` |
| `{progress}` | Progress bar such as `▓▓▓░░░░░░░`, `progress_width` wide |
| `{volume}` | Volume from `0` to `100` |
| `{speed}` | Speed such as `1.25x`, empty at normal speed |
| `{radio}` | `📻` when radio is on |

### Notifications

You get one notification per track, once its real title is known. `notifications.format` accepts `{icon}`, `{title}`, and `{artist}`. An unknown artist is left out along with the separator before it. Set `notify_on_track_change = false` to turn these notifications off.

### Highlight groups

Colors adapt to your colorscheme, and every background is transparent. Groups you set yourself are left alone, for example:

```lua
vim.api.nvim_set_hl(0, "YtPlayerPlaying", { fg = "#8ee3b5", bold = true })
vim.api.nvim_set_hl(0, "YtPlayerArtist", { fg = "#81cce5" })
```

<details>
<summary><b>Common groups and their dark defaults</b></summary>

```lua
-- Surface & borders
vim.api.nvim_set_hl(0, "YtPlayerNormal",      { fg = "#d9e2ef" }) -- defaults to your Normal foreground
vim.api.nvim_set_hl(0, "YtPlayerBorder",      { fg = "#60758d" })
vim.api.nvim_set_hl(0, "YtPlayerFrame",       { fg = "#60758d" })
vim.api.nvim_set_hl(0, "YtPlayerTitle",       { fg = "#8ee3b5", bold = true })
vim.api.nvim_set_hl(0, "YtPlayerFooter",      { fg = "#8594a8" })

-- Tabs & key hints
vim.api.nvim_set_hl(0, "YtPlayerTabActive",   { fg = "#8ee3b5", bold = true, underline = true })
vim.api.nvim_set_hl(0, "YtPlayerTabInactive", { fg = "#8594a8" })
vim.api.nvim_set_hl(0, "YtPlayerKeyHint",     { fg = "#81cce5" })

-- Playback & progress
vim.api.nvim_set_hl(0, "YtPlayerPlaying",     { fg = "#8ee3b5", bold = true })
vim.api.nvim_set_hl(0, "YtPlayerSelected",    { fg = "#8ee3b5", bold = true })
vim.api.nvim_set_hl(0, "YtPlayerProgress",    { fg = "#8ee3b5", bold = true })
vim.api.nvim_set_hl(0, "YtPlayerProgressBg",  { fg = "#60758d" })
vim.api.nvim_set_hl(0, "YtPlayerVolume",      { fg = "#81cce5" })
vim.api.nvim_set_hl(0, "YtPlayerSpeed",       { fg = "#ecc48d" })
vim.api.nvim_set_hl(0, "YtPlayerRadio",       { fg = "#ecc48d" })

-- Track metadata
vim.api.nvim_set_hl(0, "YtPlayerTitleText",   { fg = "#d9e2ef", bold = true }) -- defaults to your Normal foreground
vim.api.nvim_set_hl(0, "YtPlayerArtist",      { fg = "#81cce5" })
vim.api.nvim_set_hl(0, "YtPlayerDuration",    { fg = "#81cce5" })
vim.api.nvim_set_hl(0, "YtPlayerMuted",       { fg = "#8594a8" })
```

</details>

## Troubleshooting

Run `:checkhealth yt-player` first. It checks Neovim, `mpv`, `yt-dlp` (including its age and JavaScript runtime), the optional tools, artwork support, the connection to `mpv`, and your data files.

**Tracks don't play, are skipped, or show "Could not play …"**

The message includes the reason given by `yt-dlp` or `mpv`. After three failures in a row, further errors are hidden until a track plays.

1. Update `yt-dlp` the way you installed it, for example with `brew upgrade yt-dlp` or `pipx upgrade yt-dlp`. Use `yt-dlp -U` if you downloaded the binary.
2. Check that `mpv` can play a video on its own:

   ```bash
   mpv --no-video "https://www.youtube.com/watch?v=dQw4w9WgXcQ"
   ```

3. If YouTube returns HTTP 403, try other playback clients. Results may vary, and the setting takes effect when the plugin starts a new `mpv` process.

   ```lua
   require("yt-player").setup({
     youtube = { player_client = "android,tv_simply" },
   })
   ```

**"Sign in to confirm …"**

YouTube wants a login for this track. See [YouTube login](#youtube-login).

**mpv exits with an error**

Check that your `mpv` was built with Lua support. The packages from `brew`, `apt`, and `pacman` are.

**SponsorBlock never skips anything**

Check that `sponsorblock = true` is set and `curl` is on your `PATH`. Many videos, especially music videos, simply have no segments.

**A history or playlists file was unreadable**

This usually means the JSON was edited by hand and is no longer valid. The plugin moves the file aside to `<name>.json.corrupt-<timestamp>` instead of overwriting it. Fix the JSON in that backup and rename it back to restore your data.

## FAQ

**Does this download videos to my computer?**

No. It streams the audio only. Just the thumbnails are cached.

**Does it work with private playlists?**

Yes. Set up a [YouTube login](#youtube-login), then import them with `:YT queue_playlist <url>`.

**How do I keep an imported YouTube playlist?**

Save the queue as a local playlist with `W` in the Hub or `:YT queue_save`.

### Where data is stored

The plugin keeps its data in Neovim's own folders:

| What | Where |
|:---|:---|
| Playlists, history, last sessions, and places in long tracks | `yt-player-*.json` in `stdpath("data")` |
| Thumbnails | `nvim-yt-player/artwork` in `stdpath("cache")` |

Run `:echo stdpath("data")` to see the folder on your system.

## How it works

```
Neovim ─┐
Neovim ─┼── UNIX domain socket ──▶ mpv ──▶ yt-dlp ──▶ YouTube
Neovim ─┘
```

1. **Background player**: the first Neovim that plays something starts a detached, headless `mpv` and controls it over a UNIX domain socket at `stdpath("cache")/nvim-yt-player/ipc.sock`.
2. **Shared by all instances**: a Neovim that finds a player listening there connects to it instead of starting another. A registry tracks the open instances, and `mpv` is shut down when the last one exits (unless `keep_playing` is on).
3. **Looking ahead**: a small script inside `mpv` looks up the next track. `mpv` then gets the result from a stand-in for `yt-dlp`, which runs the real one for everything else. Both are in `stdpath("cache")/nvim-yt-player/prefetch`.
4. **Asynchronous**: Neovim runs its own `yt-dlp` processes for search, playlists, and radio through libuv, so they don't block the editor.

## Contributing

Bug reports, ideas, and pull requests are welcome. The [contributing guide](CONTRIBUTING.md) covers the codebase and how to run the tests.

## License

[MIT](LICENSE)
