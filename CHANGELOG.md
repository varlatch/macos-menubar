# Changelog

## 0.7.0 (2026-12-31)

Needs Varlatch CLI and server 0.75.0 or newer to know when a computer can no
longer ask.

- **Ask on Phone is there as long as the computer can still ask.** It shows
  from when the session is about to end, also when nothing was asked before
  and however long ago the session ended, such as on a remembered computer
  that was off for weeks. It goes away once the server says that this
  computer has to sign in (Varlatch CLI with `canAsk` in `status --json`).
  Asking by itself still stops 24 hours after the session ended.

## 0.6.1 (2026-12-24)

- **The panel grows with what you open in it.** On macOS 27 it kept the
  height it opened with, so the browser picker and its profiles were cut off.
  It now takes the room it needs, shrinks back afterwards, and the panel
  itself scrolls only when the screen is full.
- **Says when macOS blocks your browser profiles.** macOS 27 keeps apps out
  of the folders of Chrome, Edge and Brave without asking, so the picker
  showed no profiles and no reason. It now explains that and opens the right
  page of System Settings.
- **The panel opens by itself again on macOS 27**: after a click on a
  notification, on the first start, and when you open the app again.
- **All profiles…** in the picker starts open while no profile is in use yet.

## 0.6.0 (2026-12-18)

- **A signed download.** Varlatch for macOS is now a normal disk image on the
  release page, for Apple Silicon and Intel: signed with Apple Developer ID
  and notarized by Apple. Nothing is compiled on your Mac any more.
- **The Homebrew formula is now a cask**, which puts the same app in
  `/Applications`. Coming from 0.5.0 or older takes a few commands once, see
  [the README](README.md#coming-from-050-or-older). The first start of the new
  app quits the old copy, removes its link in `~/Applications` and its
  LaunchAgent, and opens at login as a regular login item. Settings,
  remembered servers, sign-ins and notification permission carry over.
- **A downloaded app says when a new version is out**, in the panel and with
  one notification. It asks GitHub for the latest release, anonymously, at
  most once an hour; **Check for new versions of this app** in Settings turns
  that off. A Homebrew install never asks.
- Opened from the disk image or straight from Downloads, the panel says to
  move the app to Applications first, and it does not register to open at
  login from there.

## 0.5.0 (2026-12-16)

- Logged-out servers stay in the panel across restarts. Log in again
  or forget an address. The app now keeps more than ten addresses.

## 0.4.1 (2026-12-07)

Needs Varlatch CLI 0.59.0 or newer for the turned-off state, `--cancel` outcomes and Edge pictures.

- **Remote renewal turned off stays off for that session.** Reads
  `remoteRenewal.disabled` from `varlatch status --json`: the **Remote
  Renewal** switch shows off and disabled with the note "Turned off for
  this session. Sign in again to turn it on.", **Ask on Phone** is hidden,
  and automatic remote renewal is skipped for that session (a request
  already waiting still shows until settled). Uses the same plain-words
  note when `remote-renewal enable` or `session renew --remote` reports
  the rule `disabled`.
- **Remote renewal edge cases:** after a `--wait` run ends unreachable (69)
  or still pending (75) with a request waiting, the app runs
  `varlatch whoami --server <url> --json` on a bounded backoff schedule
  (for disabled sessions too) so the request settles without ever creating
  a new one, stopping once pending clears, the request expires, or the
  server is removed; `session renew --remote --cancel` with no request
  waiting (exit 0, outcome `none`) clears any waiting row without showing
  an error, and already-denied (77) or already-expired (80) answers show as
  those outcomes; enable/disable notices are tied to the credential they
  were for and drop on a fresh sign-in; a stale unreachable or
  still-pending report is pruned only by a status read started after that
  run finished; an empty or missing outcome in CLI JSON falls back to the
  exit status wording or stderr summary line.
- **Edge profile pictures.** A signed-in Edge profile now shows its account
  picture instead of a letter, with a Varlatch CLI that gives it (Edge names
  the picture `Edge Profile Picture.png`).

## 0.4.0 (2026-12-05)

- **Renew from your phone** (Varlatch ADR-0074), with a Varlatch CLI that
  has `varlatch session renew --remote`. A server's **…** menu gets a
  **Remote Renewal** switch (`session remote-renewal enable` or `disable`;
  turning it on shows "Confirm remote renewal on your phone" with the
  confirmation page, and says in plain words why it cannot be turned on).
  An enrolled session that is expiring, or expired less than a day ago, is
  renewed from another device: the app runs
  `session renew --remote --wait --json` once per session on its own, and
  finishes a request still waiting when it starts. While it waits the row
  says "Waiting for approval on another device", with **Cancel**
  (`--cancel`), and a click opens the request's page in the server's
  browser profile. After an outcome the row says how it ended (denied,
  expired, cancelled, refused, chain ended) and offers **Ask on Phone** next
  to **Renew**, held back until the server's `retryAfter`; the app never
  asks again on its own. A chain still being ended shows "Finishing sign-out
  when the server is reachable" with **Clean Up Now** (`session cleanup`).
  With an older CLI nothing changes.
- **Open links in a chosen browser profile** (Varlatch ADR-0073), with a
  Varlatch CLI that has `varlatch browser` (0.58.0 or newer). Each
  server's row shows the picture of the browser profile its links open in;
  a click opens a picker with **Inherit default**, **System default**, the
  profiles in use, and **All profiles…** with a filter, **Hide** and
  **Show hidden**, plus **Open in an app window**. The header's picture is
  the default choice, for release notes and servers without their own. The
  choice is stored by the CLI (`browser set` and `unset`); hidden profiles
  are this app's own display preference.
- The dashboard, sign-in links (**Open Link**, a second **Log In**, the
  device sign-in's address) and release notes open through
  `varlatch browser open`, with the link on the CLI's standard input. A
  pending browser sign-in also offers **Open in Default Browser**. A chosen
  browser that cannot be used falls back to the default browser, with a
  notification saying why. With an older CLI, links open as before.
- The debug state file no longer holds a pending sign-in's link.

## 0.3.1 (2026-12-01)

- **The panel's footer shows the app's version** next to the CLI's, as
  `App 0.3.0 · CLI 0.54.1`. It shows even when the CLI is missing.

## 0.3.0 (2026-11-25)

Ready for Varlatch 0.50.0, whose CLI is a native macOS program instead of
a file that Node.js runs. Works with both, and with servers of both.

- Recognizes a native macOS CLI (Mach-O binary) as a release install and
  updates it with `varlatch self-update` (without `node` under `sudo`).
  Ignores `-dev` builds for self-update.
- Recognizes Homebrew copies under `/opt/homebrew/` and `/Cellar/`,
  including a native Homebrew binary, and leaves them to
  `brew upgrade varlatch`.
- **Update in Terminal** for a pre-0.50 single-file CLI (`varlatch`) checks
  the target release's `SHA256SUMS`: when the release ships a native macOS
  binary, it verifies `install.sh` against `SHA256SUMS`, asks before
  replacing anything, runs `install.sh --version <v> --dir <dir>`, and puts
  the old CLI back if the new one does not run there; otherwise it runs
  `self-update`. Sign-ins carry over.

## 0.2.1 (2026-11-20)

- **Fix: a denied or expired sign-in from another device** showed as a
  generic failure with the CLI's error lines. The CLI prints its answer as
  JSON over several lines, and the app read only the last one. It now reads
  the whole answer, so the notification says the sign-in was denied, or
  that its code expired before it was approved.

## 0.2.0 (2026-10-07)

- **Restart after an upgrade:** after `brew upgrade varlatch-menubar` (or
  a reinstall or rebuild in place), the panel shows that a newer copy is
  installed, with **Restart**, and one notification offers **Restart
  Now**. Restart waits while a sign-in is under way.

## 0.1.0 (2026-10-07)

First release, installed with
`brew install varlatch/tap/varlatch varlatch/tap/varlatch-menubar`.

- **Sessions in the menu bar**, read offline from `varlatch status --json`
  every 30 seconds: the Varlatch mark with an amber badge while a credential
  is expiring and a red one when signed out, expired, or the CLI cannot be
  used. The panel lists each server with a live countdown; a tooltip shows
  the same.
- One notification for each move into *expiring* or *expired*.
- Finds the CLI in `/opt/homebrew/bin`, `/usr/local/bin`, or `~/.local/bin`
  when opened from Finder, and runs it with a `PATH` that finds `node`.
- Opens at login; a Homebrew install does so through a LaunchAgent that
  follows `brew upgrade`.
- **Actions:** sign in, renew, and log out per server; **Verify**
  (`varlatch status --probe`) with the results on the rows; **Open
  Dashboard**. A sign-in runs without a terminal window: the panel shows it
  waiting, with **Open Link** and **Cancel**, and the result arrives as a
  notification. Quitting the app cancels it.
- **Sign in from another device** (CLI 0.14.0 or newer), for when the
  browser here has no passkey: the panel shows an address, a code, and a QR
  code of the address. Start it with **Other Device** on a waiting sign-in,
  **Sign In from Another Device** in a server's menu, or the buttons on a
  failed sign-in's and the expiry notifications.
- **Session length:** 1 to 24 hours, or the server's default of 12, for
  every sign-in the app starts.
- Expiry notifications have **Renew Now** or **Log In**.
- After a full logout, **Log In** targets the last server used.
- **First run:** without the CLI, the panel offers to install it with
  Homebrew in Terminal; with no server known, it asks for the server's
  address. **Add Server** signs in to one more.
- **CLI updates** (opt-in): an anonymous check for new releases, at most
  once an hour, with **Release Notes** and **Update in Terminal**
  (`brew upgrade varlatch`, or `varlatch self-update` for the release
  build), and one notification per release.
- Settings: session length, check interval, expiry notifications, showing
  the icon while logged out, localhost servers, the CLI path, and release
  checks.
