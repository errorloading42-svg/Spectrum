<div align="center">

<img src="ui/favicon.svg" width="96" alt="Spectrum logo">

# Spectrum

### One launcher for every game you own.

Spectrum finds the games from all your stores, puts them in one good-looking library, launches them,
and tracks every minute you play with a GitHub-style contribution heatmap.

![Windows 10/11](https://img.shields.io/badge/Windows-10%20%7C%2011-0078D4?style=for-the-badge&logo=windows&logoColor=white)
![PowerShell](https://img.shields.io/badge/PowerShell-5.1-5391FE?style=for-the-badge&logo=powershell&logoColor=white)
![Chromium](https://img.shields.io/badge/UI-Chromium%20(CEF)-4285F4?style=for-the-badge&logo=googlechrome&logoColor=white)
![Themes](https://img.shields.io/badge/themes-23-ff3d6e?style=for-the-badge)
![No admin](https://img.shields.io/badge/install-no%20admin%20needed-3dffb0?style=for-the-badge)

<img src="docs/screenshots/library.jpg" alt="Spectrum library" width="100%">

[Features](#-features) ·
[Screenshots](#-screenshots) ·
[Supported launchers](#-supported-stores-and-launchers) ·
[Install](#-install) ·
[How it works](#-how-it-works) ·
[FAQ](#-faq)

</div>

---

## ✨ Features

### 🎮 Every store in one library
Steam, Epic Games, GOG Galaxy, EA app, Ubisoft Connect, Battle.net, Xbox / PC Game Pass, itch.io and your
Minecraft launchers, all in one grid. Got a game that isn't from any store? Point Spectrum at a folder or add the
`.exe` by hand. Search by name, publisher or engine, filter by store, favourite, hide, rename, and sort by recently
played, most played, name, date added or install size.

### 📈 Playtime tracking that actually works
Spectrum checks what's running every few seconds. **Any game counts, however you started it**: from Spectrum, from
Steam, from a desktop shortcut. Sessions are saved as you play, so a crash never loses your time. It also pulls in the
playtime your launchers already know about (Steam, GOG Galaxy, itch.io, Minecraft launchers and, if you connect it, Epic),
so your history starts full, not empty.

### 🟩 A GitHub-style activity heatmap
A year of play at a glance: contribution grid (with an optional rainbow mode), current and longest streak, active days,
top games, busiest weekday and time-of-day charts. Every game also gets its own heatmap, session list and stats.

### 🖼️ Artwork and details, filled in automatically
Steam games get their official cover and hero art; itch.io games get their store covers. Anything missing is matched
against the Steam store, with optional [SteamGridDB](https://www.steamgriddb.com/) support for the rest. Spectrum also reads
each game's exe for publisher, version and description, detects the engine (Unity, Unreal, Godot, GameMaker, Ren'Py,
RPG Maker, Source…) and works out the install size.

### 🚀 All your launchers in one place
See which launchers are installed and running, how many games each one has and how long you've played them. Open any
launcher with one click, or hit **Close all launchers** to shut them all down, background helpers included. It never
touches your games or anti-cheat.

### 🎁 Free games this week
A top 10 of games you can keep for free right now on Epic, Steam, GOG, itch.io, IndieGala and more, with countdowns,
what Epic is giving away next, and Steam's most played free-to-play games. Games you already own are marked.

### 🧹 Built-in Cleaner and Uninstaller
- **Cleaner** frees space from temp files, the Recycle Bin, browser and app caches, GPU shader caches, crash dumps and
  more. Safe picks are pre-selected, and it never touches cookies, history or passwords.
- **Uninstaller** runs a program's own uninstaller, then finds and removes the folders and files it left behind.

### 🎨 23 themes, including seasonal ones
Midnight (full RGB), OLED Black, Black Out, Light, Toffee, Latte, Sakura (falling petals), Neon Tokyo, Cyberpunk,
Arctic, Forest, Ocean, Sunset, Vampire, Anime (manga ink and halftone), Christmas (snowfall), Halloween, New Year
(sparkle), Valentine's (floating hearts), Easter, Lunar New Year, St. Patrick's and Harvest (falling leaves).

### ⚡ Light on your PC
Runs at a smooth 60 fps, hides to the tray, can start with Windows, and uses next to no CPU while you play.
Quick-launch buttons for Discord, YouTube, Spotify and OBS / Streamlabs sit in the sidebar.

---

## 📸 Screenshots

<table>
<tr>
<td width="50%"><b>Library</b><br><img src="docs/screenshots/library.jpg" alt="Library"></td>
<td width="50%"><b>Game page</b><br><img src="docs/screenshots/game.jpg" alt="Game page with stats and heatmap"></td>
</tr>
<tr>
<td><b>Activity</b><br><img src="docs/screenshots/activity.jpg" alt="Activity heatmap"></td>
<td><b>Launchers</b><br><img src="docs/screenshots/launchers.jpg" alt="Launchers"></td>
</tr>
<tr>
<td><b>Free games</b><br><img src="docs/screenshots/free-games.jpg" alt="Free games this week"></td>
<td><b>Theme picker</b><br><img src="docs/screenshots/themes.jpg" alt="Theme picker"></td>
</tr>
<tr>
<td><b>Cleaner</b><br><img src="docs/screenshots/cleaner.jpg" alt="Cleaner"></td>
<td><b>Uninstaller</b><br><img src="docs/screenshots/uninstaller.jpg" alt="Uninstaller"></td>
</tr>
</table>

### Themes

<img src="docs/screenshots/themes-collage.jpg" alt="Nine Spectrum themes" width="100%">

<sub>Midnight · Black Out · Christmas · Sakura · Neon Tokyo · Cyberpunk · Anime · Halloween · Light</sub>

<details>
<summary><b>See the themes full size</b></summary>

| | |
|---|---|
| **Black Out**<br><img src="docs/screenshots/theme-blackout.jpg"> | **Christmas**<br><img src="docs/screenshots/theme-xmas.jpg"> |
| **Sakura**<br><img src="docs/screenshots/theme-sakura.jpg"> | **Neon Tokyo**<br><img src="docs/screenshots/theme-neon.jpg"> |
| **Cyberpunk**<br><img src="docs/screenshots/theme-cyber.jpg"> | **Anime**<br><img src="docs/screenshots/theme-anime.jpg"> |
| **Halloween**<br><img src="docs/screenshots/theme-halloween.jpg"> | **Light**<br><img src="docs/screenshots/theme-light.jpg"> |

</details>

<sub>The Activity, game page and heatmap screenshots use sample play history so the charts have something to show.</sub>

---

## 🗂️ Supported stores and launchers

| Source | How Spectrum finds games | Launches through | Playtime import |
|---|---|---|---|
| **Steam** | Every library in `libraryfolders.vdf`, plus app manifests | Steam | ✅ lifetime and last 2 weeks |
| **Epic Games** | Launcher manifests in `ProgramData\Epic\…\Manifests` | Epic | ✅ after you connect your account |
| **GOG Galaxy** | GOG registry entries | The game's exe | ✅ |
| **EA app** (and Origin) | Uninstall entries plus each game's `__Installer\installerdata.xml` | EA app | — |
| **Ubisoft Connect** | Ubisoft install registry entries | Ubisoft Connect | — |
| **Battle.net** | Blizzard uninstall entries (`--uid=`) | Battle.net for known games, else the exe | — |
| **Xbox / PC Game Pass** | Store packages that ship a `MicrosoftGame.config` | Windows | — |
| **itch.io** | The itch app's `butler.db`: installs, covers and playtime | exe | ✅ |
| **Minecraft** | Official launcher, CurseForge, Modrinth App and Prism Launcher instances, with version, mod loader, mod count and modpack | The instance's launcher | ✅ |
| **Your own folders** | Each sub-folder is one game. Picks the best exe and skips uninstallers, redists and crash reporters | exe | Tracked by Spectrum |

The Launchers page also detects the **Riot Client** and **Rockstar Games Launcher** so you can open and close them from Spectrum.

Every store can be switched on or off in **Settings → Store libraries**.

---

## 📦 Install

**Requirements:** Windows 10 or 11. Nothing else: Spectrum runs on the PowerShell that ships with Windows.

### Install as an app (recommended)

1. Download or clone this repository.
2. Right-click **`Install Spectrum.ps1`** → **Run with PowerShell**. No admin rights needed.
3. Open **Spectrum** from the Start menu or your desktop. The first launch scans your PC for games.

The installer builds `Spectrum.exe` with its icon and installs it to `%LOCALAPPDATA%\Programs\Spectrum`. It adds Start menu and
desktop shortcuts and an entry in **Settings → Apps → Installed apps**, where you can uninstall it. Run the installer again to update.

### Or run it straight from the folder

| File | What it does |
|---|---|
| `Spectrum.vbs` | Double-click to open Spectrum in its own window, no console |
| `Spectrum (with log).cmd` | The same, with a console showing scan and tracking logs |
| `Create Desktop Shortcut.ps1` | Right-click → Run with PowerShell once to get a desktop icon |

> **Tip:** if Windows blocks the script, right-click the file → **Properties** → tick **Unblock**, or run
> `Set-ExecutionPolicy -Scope CurrentUser RemoteSigned` once in PowerShell.

---

## 🕹️ Using Spectrum

| Shortcut | Action |
|---|---|
| `Ctrl` + `F` or `/` | Search your library |
| `Ctrl` + `1` / `2` / `3` | Library / Activity / Settings |
| `Esc` | Back |
| Double-click a card | Play |
| Right-click a game | Game menu: play, favourite, open folder, rename, hide, remove |

- **Add games** that aren't from a store with **Add game** (pick an exe) or **Settings → Game folders → Add folder**.
- **Connect Epic** in **Settings → App → Epic Games playtime** to import your Epic playtime. Spectrum never sees your password; it keeps only a sign-in token, encrypted for your Windows account.
- **Better artwork:** paste a free [SteamGridDB API key](https://www.steamgriddb.com/profile/preferences/api) into **Settings → Library & data** to fill in covers Steam doesn't have.
- **Never miss a session:** turn on **Start Spectrum with Windows**. It starts hidden in the tray, so games you open from any launcher are still tracked.

---

## 🔧 How it works

```
 ┌──────────────────────────┐        ┌───────────────────────────────┐
 │  Spectrum.exe            │  HTTP  │  spectrum.ps1  (localhost)    │
 │  Chromium window (CEF)   │◄──────►│  • store scanners             │
 │  ui/  HTML · CSS · JS    │        │  • process watcher (playtime) │
 └──────────────────────────┘        │  • metadata.ps1  (art, exe)   │
                                     │  • tools.ps1  (cleaner, free  │
                                     │    games, uninstaller…)       │
                                     └───────────────────────────────┘
```

- **Backend:** a PowerShell service (`spectrum.ps1`) serves the UI and a small JSON API on `localhost` only, protected by a per-run token.
- **Window:** `Spectrum.exe` (built from `installer/SpectrumLauncher.cs`) shows the UI in a bundled Chromium engine, CEF through CefSharp, unpacked in `installer\cef`. It doesn't depend on Microsoft Edge or WebView2.
- **Playtime:** every few seconds Spectrum checks running processes. Any process running from a game's folder counts as playing. Launcher playtime is synced every 5 minutes; time played while Spectrum was closed shows up marked "via Steam", "via itch.io" and so on.
- **Free games:** pulled from the Epic Games Store, [GamerPower](https://www.gamerpower.com/) and the Steam store, cached for an hour.

### Your data

Everything stays on your PC in `%APPDATA%\Spectrum`:

| File | Holds |
|---|---|
| `library.json` | Your games and their details |
| `sessions.json` | Every play session |
| `settings.json` | Folders, store toggles and app settings |
| Cache folders | Game icons and artwork |

Your library and playtime survive reinstalls and updates.

---

## ❓ FAQ

<details>
<summary><b>Does Spectrum replace Steam, Epic and the rest?</b></summary>

No. Your games still belong to their stores, and store games launch through their own launcher (so cloud saves, DRM and
achievements keep working). Spectrum is the one place you browse, launch and track them.
</details>

<details>
<summary><b>Do I need to launch games from Spectrum for playtime to count?</b></summary>

No. Spectrum notices any game running from its install folder, however it was started. Keep it in the tray, or turn on
**Start with Windows**, and everything is tracked.
</details>

<details>
<summary><b>Is the Cleaner safe?</b></summary>

It only touches a fixed list of known cache and temp locations, with a second check that refuses anything outside them.
Browser cleaning removes caches only, never cookies, history or passwords. Files that are in use are skipped. Items marked
**Recommended** are the safe defaults; the rest are opt-in.
</details>

<details>
<summary><b>Will "Close all launchers" close my game?</b></summary>

It never ends game processes or anti-cheat. If a game is running from a launcher, Spectrum warns you and leaves that launcher
alone unless you tick it.
</details>

<details>
<summary><b>Why does it need my Epic account?</b></summary>

Only for playtime, and only if you want it. Epic keeps playtime on its servers rather than on your PC. Everything else works without it.
</details>

<details>
<summary><b>Does it send my data anywhere?</b></summary>

No. Your library and play history never leave your PC. Spectrum only fetches public data: store artwork, Steam store details,
SteamGridDB covers (with your own key) and the free games lists.
</details>

<details>
<summary><b>How do I uninstall it?</b></summary>

**Settings → Apps → Installed apps → Spectrum → Uninstall.** Your data in `%APPDATA%\Spectrum` is kept in case you come back; delete that folder to remove it too.
</details>

---

## 🙏 Credits

- [CefSharp](https://github.com/cefsharp/CefSharp) and the [Chromium Embedded Framework](https://bitbucket.org/chromiumembedded/cef) for the app window
- [GamerPower](https://www.gamerpower.com/) for the giveaway feed
- [SteamGridDB](https://www.steamgriddb.com/) for community artwork
- Steam, Epic Games, GOG, EA, Ubisoft, Blizzard, Microsoft, itch.io, CurseForge, Modrinth and Prism Launcher for the libraries Spectrum reads

Spectrum is an independent project and isn't affiliated with or endorsed by any of the stores or launchers above.
Game names and artwork belong to their owners.

<div align="center">
<br>
<b>If Spectrum made your library nicer, give it a ⭐</b>
</div>
