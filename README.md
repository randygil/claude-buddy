# Claude Buddy

**Claude Buddy** is a free, open-source companion app for **Claude Code** on Mac and Windows. A little Claude guy shows what Claude Code is doing, puts **every slash command one click away**, and keeps your **plan usage** in view.

**On Mac and Windows.** It lives on the Touch Bar, at the top of the screen, or just above the Windows taskbar, and works with Claude Code in Terminal, VS Code and the Claude desktop app.

<img width="1085" alt="Claude Buddy on a real MacBook Touch Bar: the mascot at work, with the Status, / and Stats buttons on the right" src="docs/images/touchbar-status.png" />

| Mac, at the top of the screen | Windows, above the taskbar |
|:---:|:---:|
| <img width="430" alt="Claude Buddy at the top of a Mac screen, open" src="docs/images/island-open.png" /> | <img width="400" alt="Claude Buddy above the Windows taskbar, open" src="docs/images/windows-open.png" /> |

| **Mac** | **Windows** (beta) |
|---|---|
| `git clone https://github.com/SyedAliAsghar-512/claude-buddy.git && cd claude-buddy && ./install.sh --login` · [details](#install-on-a-mac) | **[⬇ Download ClaudeBuddy.exe](https://github.com/SyedAliAsghar-512/claude-buddy/releases/download/windows-v0.2.0-beta/ClaudeBuddy.exe)** and open it · [details](#install-on-windows) |

**Website:** https://syedaliasghar-512.github.io/claude-buddy/

> **Formerly Touchbar Claude+** (repo `touchbar-claude`). Old GitHub links, `git clone` and `git pull` still work: GitHub forwards them here.
>
> Built on [Touchbar Claude](https://github.com/nokzon/touchbar-claude) by [Janelle Tan](https://github.com/nokzon) (MIT). The mascot, its animations and the session tracking are hers.

<br>

## Where it lives

| Your computer | Where Claude Buddy shows up |
|---|---|
| **MacBook Pro with a Touch Bar** (13", 15", 16", 2016–2022) | On the **Touch Bar**, with a mascot in the Control Strip. Prefer the screen? Menu bar icon → *Show at top of screen instead* |
| **MacBook with a notch** (MacBook Pro 14"/16" from 2021, MacBook Air from 2022) | **Around the notch**: the mascot on its left, the status on its right |
| **Any other Mac** (MacBook Air up to 2020, MacBook, iMac, Mac mini, Mac Studio, Mac Pro) | A **black pill at the top centre** of the screen |
| **Windows 10 or 11** (64-bit) | A **pill just above the taskbar**. Drag it anywhere you like, or hang it from the top of the screen |

Closed, the pill shows the mascot, what Claude is doing and for how long (`!` when Claude needs you, `✓` when it's done). **Hover or click** it to open the pages. It opens by itself while Claude asks for permission, and for a moment when Claude is done. It never takes your keyboard, so commands always go to Claude.

| Mac, closed | Windows, closed |
|:---:|:---:|
| <img width="280" alt="Closed on a Mac: the mascot, Stewing, 10m" src="docs/images/island-closed.png" /> | <img width="300" alt="Closed on Windows, above the taskbar: the mascot, Thinking, 2m" src="docs/images/windows-closed.png" /> |

<br>

## The pages

Three buttons on the right switch pages: **mascot** (Status), **/** (Commands) and **bars** (Stats).

#### Status

What Claude is doing right now, with its own animation for building, reading, writing, running commands, searching, browsing and subagents.

| Mac | Windows |
|:---:|:---:|
| <img width="420" alt="Mac status page: the mascot and Running a command" src="docs/images/page-status.png" /> | <img width="420" alt="Windows status page: the mascot, Thinking, Running a command" src="docs/images/windows-status.png" /> |

#### Needs you: ✓ Yes / ✕ No

When Claude asks for permission it pulses amber and shows **✓ Yes** and **✕ No**. They bring that session to the front and press **Return** (Yes) or **Esc** (No), exactly as if you'd answered it yourself.

| Mac | Windows |
|:---:|:---:|
| <img width="420" alt="Mac: Needs you, with Yes and No buttons" src="docs/images/mac-waiting.png" /> | <img width="420" alt="Windows: Needs you, with Yes and No buttons" src="docs/images/windows-waiting.png" /> |

#### Sessions

*(Added in this fork.)* One button per open Claude Code session: a dot for its state (amber needs you, blue working, green done), the project, its branch, the profile it runs under and how long it has been working. **Tap one to go to it**: in Ghostty, Terminal and iTerm you land on its own tab, elsewhere its app comes to the front. The first time, macOS asks whether Claude Buddy may control your terminal.

The Sessions button carries how many sessions are open, in amber while one of them needs you. **+** on the left of the page swaps the sessions for the folders you've used Claude Code in (every profile, most recent first): tap one and a new Ghostty window opens there and starts `claude`, or tap **✕** to go back. To start something else, such as a shell function for another profile, run `defaults write com.touchbarclaude.app newSessionCommand claudework`.

**Several Claude Code accounts.** If you run other profiles through `CLAUDE_CONFIG_DIR` (say `~/.claudework`), `./install.sh` adds the hooks to each of them, their sessions show up tagged with the profile (`work`), and today's stats count them too.

#### / Commands

Every slash command: Claude Code's built-ins (`/compact`, `/clear`, `/context`, `/usage`, `/model`...), **your** commands and skills, the **project's** `.claude/commands`, and the skills of the **plugins** you've turned on. Click one and it's typed into the window running Claude; you press Return, or turn on **Run slash commands right away** to send it too. Where there's no terminal (the Claude app, the VS Code panel), terminal-only commands are left out.

| Mac | Windows |
|:---:|:---:|
| <img width="420" alt="Mac commands page: compact, clear, context, usage, model, rewind, resume" src="docs/images/page-commands.png" /> | <img width="420" alt="Windows commands page: every slash command as a button" src="docs/images/windows-commands.png" /> |

Colours: white for built-ins, gold for the project's, coral for yours, blue for plugins.

#### Stats

**5-hour and weekly plan usage** (with a bar that turns yellow, then red, and when each resets), how full the **context** is, and **today's tokens, prompts and sessions** across every session. Plan usage is account-wide, so it shows even when you work in the Claude app. Usage limits only exist for Claude subscriptions, not API keys.

| Mac | Windows |
|:---:|:---:|
| <img width="420" alt="Mac stats page: 5 hours 3 percent, week 23 percent, context 234k of 1M, 11.6M tokens today, 4 prompts" src="docs/images/page-stats.png" /> | <img width="420" alt="Windows stats page: 5 hours, week, context, tokens today, prompts, sessions" src="docs/images/windows-stats.png" /> |

<br>

## Mac and Windows side by side

| | Mac | Windows (beta) |
|---|:---:|:---:|
| Live status and the mascot's animations | ✓ | ✓ |
| Status, Commands and Stats pages | ✓ | ✓ |
| ✓ Yes / ✕ No when Claude asks | ✓ | ✓ |
| Opens by itself when Claude needs you | ✓ | ✓ |
| Comes and goes with Claude | ✓ | ✓ |
| Checks for updates, updates after you say yes | ✓ | ✓ |
| Touch Bar | ✓ | – |
| Drag it anywhere | – | ✓ |
| Tells you | sounds | notifications |

<br>

## Install on a Mac

You need macOS 12 or later and the Xcode Command Line Tools (`xcode-select --install`) or Xcode.

```bash
git clone https://github.com/SyedAliAsghar-512/claude-buddy.git
```

```bash
cd claude-buddy
```

```bash
./install.sh --login
```

This builds Claude Buddy, copies it to `/Applications`, adds the Claude Code hooks to `~/.claude/settings.json` (a backup is saved next to it as `settings.json.claudebar-backup`), and starts it, now and every time you log in. From then on it appears whenever Claude is running. Leave off `--login` to start it yourself. Sessions you already had open in Terminal pick up the status line when you restart them.

**Allow typing commands (one time).** The first time you click a command or ✓ Yes / ✕ No, macOS asks to let Claude Buddy control your computer: turn it on in **System Settings → Privacy & Security → Accessibility**, then click again. If you have an Apple Development certificate (any Xcode sign-in gives you one), the build is signed with it, so you only allow it once. Without one, run `./make-signing-cert.sh` once before `./install.sh`.

**Already have a status line?** The installer leaves yours in place, so the context limit and usage won't show. To get both, add this near the top of your status line script:

```bash
input=$(cat)
[ -x "$HOME/.claude/claudebar/claudebar-statusline.sh" ] && printf '%s' "$input" | "$HOME/.claude/claudebar/claudebar-statusline.sh"
```

If your script already has a line like `input=$(cat)`, add only the second line below it, using your own variable name. Thanks to [@TheIrrelevant](https://github.com/TheIrrelevant) for the tip!

<br>

## Install on Windows

You need **Windows 10 or 11 (64-bit)** and [Claude Code](https://docs.claude.com/en/docs/claude-code/setup).

1. **[Download ClaudeBuddy.exe](https://github.com/SyedAliAsghar-512/claude-buddy/releases/download/windows-v0.2.0-beta/ClaudeBuddy.exe)** (about 70 MB, no .NET install needed).
2. Open it. Windows may say **"Windows protected your PC"** because the beta isn't code-signed yet: click **More info → Run anyway**.
3. Click **Yes** to install. It copies itself to `%LOCALAPPDATA%\ClaudeBuddy`, connects to Claude Code (it adds hooks to `%USERPROFILE%\.claude\settings.json`, with a backup saved next to it) and starts when you log in.
4. Start a new Claude Code session and look above your taskbar.

The Windows version is a beta: it's tested on Windows with simulated Claude Code sessions ([test script](windows/tests/test.ps1)), but hasn't been used much with real ones yet. Please [open an issue](https://github.com/SyedAliAsghar-512/claude-buddy/issues) with a screenshot if something looks off.

<br>

## Everyday use (๑'ᵕ'๑)⸝*

| | Mac (menu bar icon) | Windows (tray icon, right-click) |
|---|---|---|
| Show or hide it | Show / Hide | Show / Hide Claude Buddy |
| Where it sits | Show at top of screen instead (Touch Bar Macs) | Position, or just drag it |
| Send commands without pressing Return | Run slash commands right away | Run slash commands right away |
| Only while Claude is running | Only while Claude is running | Only while Claude is running |
| Get told | Sound when Claude needs you / finishes | Notifications |
| See the animations | Preview animation | Preview animation |
| Updates | Check for Updates…, Check for updates automatically | Check for Updates…, Check for updates automatically |
| Quit | Quit Claude Buddy | Quit Claude Buddy |

**Comes and goes with Claude.** Claude Buddy shows up when you open the Claude desktop app or start `claude` in a terminal or editor. A few seconds after they've all closed it goes away completely, and sleeps at about 0.1% CPU until Claude starts again.

<br>

## Updating 〜⁠(⁠꒪⁠꒳⁠꒪⁠)⁠〜

Claude Buddy checks GitHub **once a day** and **asks before updating**:

- **Mac:** a **dot** appears on its menu bar icon, with **Update Claude Buddy…** in the menu. It pulls the new version, rebuilds and restarts after you confirm. By hand: `cd claude-buddy && git pull && ./install.sh --login` (installed as Touchbar Claude+? use your `touchbar-claude` folder: it still works, and installs Claude Buddy in place of the old app).
- **Windows:** a notification and **Update to …** in the tray menu. It downloads the new `ClaudeBuddy.exe`, checks it against the release's SHA-256, and restarts after you say yes. (0.1.0 can't update itself: download the latest once and open it.)

To hear about new versions, click **Watch → Custom → Releases** at the top of the GitHub page.

<br>

## What the mascot does (╭ರ_•́)

#### Ready

<img width="1085" height="30" alt="Ready" src="https://github.com/user-attachments/assets/058f16f5-76c1-4f45-9292-b77e7c42cda8" />

#### Building

<img width="1085" height="30" alt="Building" src="https://github.com/user-attachments/assets/f3cc5c26-6fd3-4e77-859f-e0691de239e5" />

#### Needs you

<img width="1085" height="30" alt="Needs you" src="https://github.com/user-attachments/assets/0b59dc49-53f1-4e6f-96f6-c5e7075de15d" />

#### Done

<img width="1085" height="30" alt="Done" src="https://github.com/user-attachments/assets/a2861c89-4eed-4410-bb4d-6cda91e292b5" />

It also takes a coffee break on long jobs, celebrates a `git push`, commit or passing tests, and sleeps at night. On Windows the animations are rendered from the same Mac drawing code, so the buddy looks the same everywhere.

- **Click** the mascot to jump back to your Claude session.
- **Hold** it (Mac) for details: model and effort, context, usage, project and branch.

<br>

## Uninstall (•́ ᴖ •̀)

- **Mac:** `./install.sh --uninstall` removes the app, the hooks, the status line, the login item and its files in `~/.claude/claudebar`.
- **Windows:** right-click the tray icon → **Uninstall Claude Buddy…** removes the hooks (your other Claude Code settings stay), the login item and the app.

You can also turn Claude Buddy off in Privacy & Security → Accessibility on the Mac.

<br>

## How it works

- Claude Code's **hooks** tell Claude Buddy what each session is doing: `hooks/claudebar-hook.sh` on the Mac, `ClaudeBuddy.exe --hook` on Windows. Both write the same files to `~/.claude/claudebar`.
- A **status line** saves what Claude Code gives status lines (plan usage, context window). It prints nothing.
- The app reads those files, the session transcripts in `~/.claude/projects` and the Claude app's own files. Its only network use is checking GitHub for updates once a day, which you can switch off.

| Where | What's in it |
|---|---|
| `Sources/` | The Mac app (Swift): `main.swift` (Touch Bar, pages, menu), `Island.swift` (top of the screen), `Mascot.swift` (the mascot), `Commands.swift`, `Stats.swift`, `Details.swift`, `Desktop.swift`, `Presence.swift`, `Updater.swift` |
| `hooks/`, `install.sh`, `build.sh` | The Mac hooks and installer |
| `windows/ClaudeBuddy/` | The Windows app (C#, WPF): `Pill.cs`, `TrayApp.cs`, `Hook.cs`, `StatusModel.cs`, `Commands.cs`, `Stats.cs`, `Updater.cs`, `Setup.cs` |
| `windows/tools/export-sprites.sh` | Renders the Mac mascot's animations into sprite sheets for Windows |
| `windows/tests/test.ps1`, `.github/workflows/windows.yml` | Builds and tests the Windows app on a real Windows machine on every change |

Building the Windows app yourself: `dotnet publish windows/ClaudeBuddy/ClaudeBuddy.csproj -c Release -r win-x64 --self-contained true -p:PublishSingleFile=true` (on Windows, a Mac or Linux with the .NET 9 SDK).

<br>

## Questions

**What is Claude Buddy?** A free, open-source companion app for Claude Code. A little animated mascot shows what Claude Code is doing right now, every slash command is one click away, and your 5-hour and weekly plan usage is always in view. It works with Claude Code in Terminal, VS Code and the Claude desktop app.

**Does it work on Windows?** Yes, in beta: on Windows 10 and 11 it's a small pill just above the taskbar that you can drag anywhere. [Download ClaudeBuddy.exe](https://github.com/SyedAliAsghar-512/claude-buddy/releases/download/windows-v0.2.0-beta/ClaudeBuddy.exe) and open it.

**Do I need a Touch Bar?** No. On MacBooks with a Touch Bar it lives on the Touch Bar; on every other Mac it sits at the top of the screen, around the notch if there is one.

**Is it free?** Yes, MIT-licensed. It runs on your computer and only goes online to check GitHub for updates.

**Is it made by Anthropic?** No. Claude Buddy is an independent open-source project, built on Touchbar Claude by Janelle Tan, and not affiliated with Anthropic.

<br>

## License

Original [Touchbar Claude](https://github.com/nokzon/touchbar-claude) made by [Janelle Tan](https://github.com/nokzon). Claude Buddy by [@SyedAliAsghar-512](https://github.com/SyedAliAsghar-512). Released under the [MIT License](LICENSE).

If you share or build on this, please keep the copyright notice and link back to both.
