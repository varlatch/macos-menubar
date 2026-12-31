<p align="center">
  <img src="assets/app-icon-256.png" width="96" alt="">
</p>

<h1 align="center">Varlatch for macOS</h1>

<p align="center">
  Your <a href="https://github.com/varlatch/varlatch">Varlatch</a> sessions in the macOS menu bar:
  which servers you are signed in to, when each credential expires,
  and one-click sign-in, renewal, and sign-out.
</p>

<p align="center">
  <a href="LICENSE"><img src="https://img.shields.io/badge/license-Apache--2.0-blue" alt="License: Apache-2.0"></a>
  <a href="https://github.com/varlatch/macos-menubar/releases/latest"><img src="https://img.shields.io/github/v/release/varlatch/macos-menubar?label=release" alt="Latest release"></a>
</p>

<p align="center">
  <img src="assets/screenshot.png" width="386" alt="The Varlatch panel: two servers, one with 5h 41m left and one expiring with 1h 11m left, both verified, with Renew buttons, Verify and Dashboard at the top, and the CLI version at the bottom">
</p>

**[Download for macOS](https://github.com/varlatch/macos-menubar/releases/latest)**
(13 or newer, Apple Silicon and Intel; signed and notarized), or with Homebrew:

```bash
brew trust varlatch/tap
brew install --cask varlatch/tap/varlatch-menubar
```

Everything it shows comes from `varlatch status --json`, which reads local
files only; see [Install](#install).

## What it shows

The Varlatch mark in the menu bar, in the system's own monochrome, with a
small badge when something needs attention:

- **no badge:** every session is live
- **amber:** less than 20% of a credential's lifetime remains
- **red:** signed out, a credential has expired, or the CLI cannot be used
  (the mark is dimmed then)

A click opens a panel with one row per server and a live countdown
("Logged in, 3h 12m left"), or what stands in the way: no CLI, a CLI too
old for `varlatch status`, or its error. Hovering the icon shows the same
in a tooltip.

Each session has **Renew** (or **Log In** once expired) and a menu with **Open
Dashboard**, **Copy Address**, and **Log Out**. Above them, **Verify**
checks every stored credential with its server (`varlatch status --probe`)
and puts the result on its row, and **Dashboard** opens your server in the
browser.

After logout, including from the terminal, the panel keeps a dimmed row
for each server it has seen. Choose **Log In**, **Other Device** when
supported, or **Forget** to remove the address. Right-clicking the row
offers the same actions. These rows survive restarts, follow the localhost
setting and do not affect the icon or trigger expiry alerts.

Signing in needs no terminal window. The CLI opens your browser for the
passkey prompt, and while it waits the panel shows "Signing in to …" with
**Open Link**, for when the page opened in the wrong browser, and
**Cancel**. The result arrives as a notification. Renewing is signing in
again: the CLI revokes the credential it replaces only after the new one is
verified and saved, so a cancelled or failed sign-in never signs you out.
Quitting the app cancels a sign-in it started.

## First run

Without the `varlatch` CLI, the panel explains what it is for and offers
**Install in Terminal**, which opens Terminal and runs
`brew install varlatch/tap/varlatch` (the app picks the CLI up by itself
once it is there), or **Copy Command**. Without Homebrew, it points to
[brew.sh](https://brew.sh) first. Releases before 0.50 need Node.js 22 or
newer, which the Homebrew formula brings along; from 0.50, the CLI is a
native program and needs no Node.js.

With the CLI but no server known yet, the panel asks for the server's
address (`varlatch.example.com`; `https://` is added when no scheme is
given), and **Connect** starts the browser sign-in. **Add Server** below
the server list opens the same form, even when logged out.

## Open links in a browser profile

If you keep work and personal browser profiles apart, the passkey you need
may be in another profile than the one macOS opens. With Varlatch CLI
`varlatch browser` (Chrome, Chromium, Edge and Brave), you choose which
browser and profile opens each server's links. The choice lives in the CLI,
so `varlatch login` in a terminal uses it too.

Each server's row shows the picture of the profile its links open in (the
account picture, or a coloured circle with the profile's first letter; a
globe for the system's default browser). Click it to choose: **Inherit
default**, **System default**, the profiles already in use, or **All
profiles…**, which lists every profile with its browser, name, account and
directory, with a filter. **Open in an app window** opens the server's own
pages (the dashboard and the sign-in page) in a window without tabs; a
small window mark on the picture shows it is on. The picture in the panel's
header is the default choice: for release notes and for servers without a
choice of their own. **All profiles…** starts open while no profile is in
use yet.

**No profiles on macOS 27?** macOS now keeps apps out of the folders of
Chrome, Edge and Brave, without asking you. The panel then says so. In
System Settings, under **Privacy & Security**, **Files & Folders** (**Open
System Settings** goes there), open **Varlatch**, turn on the browser, and
open the panel again.
Varlatch reads the profiles' names, accounts, pictures and colours there,
nothing else.

**The switch turns itself off again?** macOS can still hold a permission saved
for an older Varlatch that was signed differently, such as one built by
Homebrew before the signed app. Clear it in Terminal, open the panel once, and
turn the browser on again:

```sh
tccutil reset SystemPolicyAppDataDetailed com.varlatch.menubar
```

This only resets Varlatch's own access to other apps' data.

**Hide** leaves a profile out of the full list (**Show hidden** brings it
back). Hiding only tidies this app's list: it never changes where links
open, and a profile in use always shows. The app keeps the hidden profiles
as browser and directory pairs in `hidden-profiles.json` in its Application
Support directory, and forgets one once the CLI lists that browser without
it.

The dashboard, sign-in links and release notes open through
`varlatch browser open`, which hands the link to the CLI on its standard
input, never on a command line. If the chosen browser or profile cannot be
used, the link opens in the default browser and a notification says why.
While a browser sign-in waits, **Open in Default Browser** opens its page
in the system's default browser once. With a CLI that has no `browser`
command, none of this shows and links open in the default browser as
before.

## Sign in from another device

<p align="center">
  <img src="assets/screenshot-device.png" width="386" alt="Signing in from another device: the panel shows the address vl.example.com/device, the code BCDF-GHJK, how long the code lasts, and a QR code of the address, with Copy Code, Open Link, and Cancel">
</p>

When the browser on this Mac has no passkey for your server, sign in from
another device instead: **Other Device** on the panel while a sign-in waits,
**Sign In from Another Device** in a server's menu, or **Use Another
Device** on a failed sign-in's notification (the expiry notifications have
an **Another Device** button too). The panel shows an address, a code, and
a QR code of the address for a phone's camera. Open the address on any
device, sign in with your passkey, enter the code, and approve. The app
collects the new credential, and as with a browser sign-in, the CLI revokes
the credential it replaces only once the new one is saved. The code lasts
10 minutes. This needs Varlatch CLI 0.14.0 or newer; with an older CLI these
buttons do not show.

Moving into *expiring* or *expired* triggers one notification each, with
**Renew Now** or **Log In**. The app asks for permission to notify when it first starts; without it, it
works the same, just silently.

Servers on `localhost` or `127.*` are left out unless **Show localhost
servers** is on.

## Renew from your phone

With a Varlatch CLI that has `varlatch session renew --remote` (Varlatch
ADR-0074, a varlatchd server), a session on this Mac can be renewed with
your approval on another device, such as your phone, without signing in at
the Mac again. The app runs the CLI only; it never talks to a server
itself.

- **Remote Renewal** in a server's **…** menu turns it on or off
  (`varlatch session remote-renewal enable` or `disable`). Turning it on
  needs a passkey confirmation: the row says "Confirm remote renewal on
  your phone", and a click opens the confirmation page. Turning it off
  stays off for that session: sign in again before turning it back on. Only
  a session signed in at this Mac in the browser or with a code can be
  enrolled; the row says why when it cannot (a token or OIDC session, no
  sign-in method recorded, an agent-safe run, blocked by an admin, a server
  too old).
- When an enrolled session is about to expire, or expired less than a day
  ago, the app asks for a renewal on its own, once per session
  (`varlatch session renew --remote --wait --json`). While it waits, the row
  says "Waiting for approval on another device", with **Cancel**; a click
  on the line opens the request's page in the server's browser profile. A
  request still waiting when the app starts is picked up again.
- After a denial, an expiry, a cancel or a refusal the app does not ask
  again on its own. The row says how it ended and offers **Ask on Phone**
  next to **Renew** (renewing at this Mac), held back until the time the
  server gives when it asks you to wait.
- **Ask on Phone** is there once the session is about to end or has ended,
  for as long as the server lets this Mac ask, and always in the **…** menu
  until then.
- After signing out or in again while the server could not be reached,
  the row says "Finishing sign-out when the server is reachable", with
  **Clean Up Now** (`varlatch session cleanup`).

With an older CLI none of this shows, and the app works as before.

## Updates

With **Check for new CLI releases** on, the panel's footer shows when a
newer CLI release is out, with **Release Notes** and, for a CLI the app
knows how to update, **Update in Terminal**: `brew upgrade varlatch` for a
Homebrew CLI, `varlatch self-update` for the native release CLI, or a
checked update in Terminal for a pre-0.50 release file (which verifies
`install.sh`'s SHA-256 against `SHA256SUMS` and runs its bootstrap from
0.50, or `self-update` before that; Varlatch 0.11.0 and newer; install
`cosign` for an independent signature check). Each checks the download
against `SHA256SUMS` and asks before replacing anything. A CLI built from
a source checkout, or installed some other way, gets the release notes. A
new release also triggers one notification.

The app itself:

- **Installed with Homebrew:** `brew upgrade varlatch-menubar`.
- **Downloaded:** the panel and one notification say when a new version is
  out, with **Download**, which opens its page. Quit Varlatch and replace the
  copy in Applications. Turn the check off with **Check for new versions of
  this app** in Settings.

Homebrew quits a running app and opens the new version. After replacing the
app by hand while it runs, the panel and one notification offer **Restart**
within a minute. Restart waits while a sign-in is under way, since quitting
would cancel it.

## Privacy

The app runs `varlatch status --json` on a timer. That command reads
`~/.config/varlatch/credentials.json` and repository-local state; it makes
no network requests and never uses a stored credential. The app never reads
the credentials file itself. The only network requests are the ones you
start with a click (sign in, renew, verify, log out, remote renewal), the
CLI's own requests when the app asks for a remote renewal on its own (see
[Renew from your phone](#renew-from-your-phone)) and anonymous requests to
GitHub's API for the latest release: of the CLI with **Check for new CLI
releases** on (off by default), and of this app with **Check for new versions
of this app** on (on by default, and only in a downloaded copy; a Homebrew
install never asks). The answers are kept in `update.json` and
`app-update.json` in `~/Library/Application Support/com.varlatch.menubar/`.
Each check runs twice a day in the background, again when you open the panel and
the last one is over an hour old, and when the cache names an older release
than the version you have; never more than once an hour. The servers you used
are remembered in `servers.json` in the same directory. The browsers and
profiles come from `varlatch browser list --json`, which reads only the
browsers' profile lists; their names, accounts and pictures stay in the
panel and are never logged or written anywhere by the app. For a browser
the CLI does not list, the app checks whether macOS lets it open that
browser's profile list, without reading it.

## Settings

**Varlatch > Settings** (the gear in the panel), stored in the app's user
defaults (`defaults read com.varlatch.menubar`):

- **Open at login** (on): starts the app when you log in.
- **Session length** (the server's default, 12 hours): how long a new
  sign-in lasts, from 1 to 24 hours. Applies to every sign-in the app
  starts, renewals included.
- **Check sessions every** (30 seconds, at least 15).
- **Notify before a session expires** (on).
- **Show in the menu bar when logged out** (on). With it off, the icon
  disappears while no credentials are stored; open the app again (from
  Finder, Spotlight, or Launchpad) to get to Settings.
- **Show localhost servers** (off).
- **CLI path** (automatic): the CLI to run, for one installed somewhere
  else or a development build. **Choose…** picks the file.
- **Check for new CLI releases** (off).
- **Check for new versions of this app** (on; shown only in a downloaded copy).

## Finding the CLI

Apps opened from Finder do not get your shell's `PATH`, so the app looks
for `varlatch` in `/opt/homebrew/bin`, `/usr/local/bin`, and
`~/.local/bin`, and runs it with those directories in front of the `PATH`,
so a pre-0.50 release CLI finds `node` too.

## Opening at login

On its first start from an Applications folder, the app registers as a login
item. It shows as "Varlatch" in **System Settings > General > Login Items &
Extensions**, and **Open at login** in its Settings turns it off.

## Install

Needs macOS 13 or newer, on Apple Silicon or Intel. The app is signed with
Apple Developer ID and notarized by Apple.

**Download:** open `Varlatch-X.Y.Z.dmg` from the
[latest release](https://github.com/varlatch/macos-menubar/releases/latest),
drag Varlatch into Applications, and open it there. The first time, macOS asks
whether to open an app downloaded from the internet: choose **Open**. The app
then helps you install the `varlatch` CLI if you do not have it.

**Homebrew:** this installs the same app into `/Applications`, with the CLI:

```bash
brew trust varlatch/tap
brew install --cask varlatch/tap/varlatch-menubar
open /Applications/Varlatch.app
```

On its first start the app asks to send notifications, opens its panel, and
sets itself to open at login.

**Uninstall:** turn off **Open at login** in Settings first, quit the app,
then run `brew uninstall --cask varlatch-menubar`, or move Varlatch from
Applications to the Trash. Its settings are in
`defaults read com.varlatch.menubar` and its state in
`~/Library/Application Support/com.varlatch.menubar`; delete them too for a
clean slate (`brew uninstall --cask --zap varlatch-menubar` does). The CLI and
your sign-ins stay until you remove them (`brew uninstall varlatch`).

### Coming from 0.5.0 or older

Those versions came from a Homebrew formula that compiled the app on your Mac
and opened it through a link in `~/Applications`. The formula is now a cask:

```bash
brew update
brew trust varlatch/tap
brew uninstall --formula varlatch-menubar
brew install --cask varlatch/tap/varlatch-menubar
open /Applications/Varlatch.app
```

If you trust the whole tap, `brew update` installs the cask by itself; run the
rest all the same. Open the new app once: it quits the old copy,
removes the old `~/Applications/Varlatch.app` link and LaunchAgent
(`com.varlatch.menubar.login.plist`), and opens itself at login instead, if
you had that on. Your settings, remembered servers, sign-ins and notification
permission carry over.

## Building from source

For working on the app. Needs Apple's Command Line Tools
(`xcode-select --install`); Xcode is not required.

```bash
scripts/bundle.sh          # builds build/Varlatch.app, signed ad hoc
open build/Varlatch.app
```

`scripts/bundle.sh --version 1.2.3` sets the app's version (default: the
latest `v*` tag), and `--universal` builds for Apple Silicon and Intel.
Options after `--` go to `swift build`. How releases are built, signed and
checked: [docs/releasing.md](docs/releasing.md).

## Development

- `Sources/VarlatchKit`: the logic (finding and running the CLI, reading
  its status, the expiry rules), testable without a window server.
- `Sources/Varlatch`: the SwiftUI app.
- `scripts/test.sh` runs the tests (Swift Testing), with Xcode or the
  Command Line Tools.
- `Tests/fake-varlatch` stands in for the CLI, in the tests and for trying
  the app without a server: point **CLI path** at it
  (`defaults write com.varlatch.menubar cliPath "$PWD/Tests/fake-varlatch"`)
  and give it a directory with a `status.json` (and, for the browser
  choice, a `browser-list.json`) in `FAKE_VARLATCH_DIR`. See the script for
  the rest.
- `swift scripts/make-icons.swift` makes the icons in `Resources/` from the
  marks in `assets/`.

To check the running app without clicking through it, turn on its debug
hooks and open it again:

```bash
defaults write com.varlatch.menubar debugHooks -bool true
```

It then keeps its state in
`~/Library/Application Support/com.varlatch.menubar/debug-state.json` and
answers `notifyutil -p com.varlatch.menubar.debug.<name>`, where `<name>` is
`dump-state`, `open-panel`, `settings`, `refresh`, `sign-in`, `device`,
`cancel`, `verify`, `logout`, `ask-on-phone`, `cancel-remote-renewal`,
`open-remote-renewal-page`, `remote-renewal-on`, `remote-renewal-off`,
`clean-up`, `quit`, `check-releases`, `check-app-releases`, `install-cli`, `check-app-update`, or
`restart` (the actions use the first server shown).

See [`CHANGELOG.md`](CHANGELOG.md) for what changed in each release.

## License

Copyright © 2026 Robotsson. Licensed under the Apache License 2.0; see
[`LICENSE`](LICENSE).
