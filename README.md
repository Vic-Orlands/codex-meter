# Codex Meter

Codex Meter keeps Codex, Cursor, and Claude limits visible without handing credentials to an authentication library.

![Codex Meter menu-bar interface](docs/images/codex-meter-preview.png)


## Why I built it

I built Codex Meter because checking usage limits and moving between accounts felt more awkward than it needed to be; I had to log out and then sign into the next account and with codex current logout error I get when I log out, it was even more pertinent that I build it for myself.

I wanted one calm, dependable place where I could see the information that matters, switch accounts quickly, and get back to work without digging through dashboards unnecessary sign out and sign in.

Privacy also mattered just as much as I did not want to hand my `auth.json` file to an unfamiliar package or authentication library. There are other libs that do this same thing though but I have llm tokens and it's a simple app so why not. Codex Meter works with the official Codex app server and keeps account credentials on the Mac. The result is a small, focused utility that feels native, stays out of the way, and makes everyday Codex use noticeably smoother.

## What it does

Codex Meter brings the essential details from Codex and Cursor into a polished menu-bar interface (See image above). It is designed to be quick to read, pleasantly compact, and genuinely useful throughout the day.

- Shows the current 5-hour and weekly Codex limits, remaining percentages, and reset times.
- Displays available credits, lifetime token usage, and activity streaks.
- Keeps multiple Codex accounts organised and switches the desktop app to the selected account.
- Shows Claude desktop’s most recently recorded five-hour, weekly, and model-specific usage percentages.
- Shows Cursor plan usage, on-demand spending, token totals, and billing-cycle timing.
- Presents token activity in a clear 16-week heatmap with daily, weekly, and cumulative views.
- Refreshes the active Codex percentage in the menu bar every minute and loads the fuller usage details when opened.
- Includes a lightweight, dependency-free CLI for macOS and Linux.
- Keeps credentials local, with no analytics, telemetry, or remote database.

## Install

### macOS menu-bar app

Clone and build the app locally:

```sh
git clone https://github.com/Vic-Orlands/codex-meter.git
cd codex-meter
Scripts/build-app.sh
open "dist/Codex Meter.app"
```

Requirements:

- macOS 14 or newer
- The official Codex CLI installed and signed in
- Cursor installed and signed in for Cursor usage
- Claude desktop installed and signed in for Claude usage (open its usage panel to populate local history)

### Command line on macOS or Linux

The CLI requires Python 3.9+ and the official Codex CLI. It has no Python package dependencies.

```sh
git clone https://github.com/Vic-Orlands/codex-meter.git
cd codex-meter
Scripts/install-cli.sh
```

Ensure `~/.local/bin` is on `PATH`, then run:

```sh
codex-meter
codex-meter --watch 60
codex-meter --json
```

Use `--codex PATH` when Codex is not on `PATH`, or `--codex-home PATH` to inspect another Codex home.

### Ubuntu desktop app

Ubuntu 22.04 or newer can run Codex Meter as a GTK desktop and tray app. It
supports multiple Codex accounts, safe account switching, usage history, and
Cursor usage from Cursor's local signed-in session:

![Codex Meter Ubuntu tray interface](docs/images/codex-meter-linux.png)

```sh
git clone https://github.com/Vic-Orlands/codex-meter.git
cd codex-meter
Scripts/install-ubuntu.sh
gtk-launch io.github.vicorlands.CodexMeter
```

Pass `--autostart` to the installer to start Codex Meter when you sign in. The app
requires Python 3, GTK 3, Ayatana AppIndicator, and the official Codex CLI. On a
minimal Ubuntu installation, install the desktop bindings with:

```sh
sudo apt install python3-gi gir1.2-gtk-3.0 gir1.2-ayatanaappindicator3-0.1
```

## Privacy model

- No third-party runtime dependencies.
- OAuth, refresh-token handling, account details, rate limits, credits, and Codex usage come from the installed official `codex app-server` process.
- Each macOS app account has an isolated `CODEX_HOME` under `~/Library/Application Support/CodexMeter/Accounts`.
- Codex Meter never decodes or logs `auth.json`. Account switching uses an atomic local copy and enforces `0600` permissions.
- No analytics, telemetry, or remote database.

Cursor support opens Cursor's VS Code-style state database read-only and uses its existing short-lived access token only in memory with an ephemeral URL session. The token is never refreshed, printed, copied, or persisted. Cursor usage comes from Cursor's signed-in dashboard endpoints, which are not a documented public API and may need maintenance if Cursor changes them.

Claude support reads only `~/Library/Application Support/Claude/plan-usage-history.json`, including history formats 1 and 2. It does not access Claude cookies, Keychain, or tokens, and makes no Claude network requests. Readings are snapshots saved by Claude, not live polling of its API; the UI shows their recorded time and flags readings older than an hour. Reset times and token totals are not present in this file. Claude may change this private file format.

Account switching waits for Codex to exit before replacing credentials, allows 15 seconds for a graceful quit, and force-quits a stuck process before reopening the original app bundle. Finish active work before switching accounts.

## Build locally

```sh
git clone https://github.com/Vic-Orlands/codex-meter.git
cd codex-meter
swift test
Scripts/build-app.sh
open "dist/Codex Meter.app"
```

Run the CLI tests with:

```sh
python3 -m unittest Tests/cli_test.py
```

## Platform scope

The macOS interface uses SwiftUI and AppKit. Ubuntu has a GTK 3 and Ayatana
AppIndicator interface; the CLI also runs on macOS and Linux. Both desktop apps
use the official Codex app-server boundary without parsing credentials. Cursor
tracking opens Cursor's platform-specific state database read-only and keeps its
short-lived session token only in memory.

## License

MIT
