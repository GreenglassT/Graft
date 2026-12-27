# Updating Graft

Graft downloads and checks a newer version by itself, and installs it when you
restart or quit.

## How Graft updates

Once a day while it's open (or when you choose Help › Check for Updates…),
Graft asks GitHub whether a newer version is out. If one is, it downloads it
in the background, then shows **Restart to Update** in a banner at the bottom
of the main window. If you don't restart, it installs the update when you quit
Graft. While Check for Updates… asks, the banner says "Checking for Graft
updates…".
- Each download updates from its own zip: `Graft.zip` for Apple silicon,
  `Graft-Intel.zip` for the Intel build. A release without yours has no
  update for your Mac yet, and Graft never installs the other one.
- A release that needs a newer macOS than your Mac has is no update for your
  Mac either: Graft downloads it once, finds it needs a newer macOS, deletes
  it and stays on the version you have. It doesn't download that release
  again until your Mac has that macOS.
- Before it calls a download ready, Graft checks it: the SHA-256 GitHub lists
  for it, then that the app inside is Graft, newer than yours, the same build
  as yours, signed with the same developer's Developer ID as yours and
  notarized by Apple. A download
  that fails any check is deleted, and the banner links to the release page
  instead. A Graft you built yourself, which has no Developer ID, doesn't
  update itself.
- The old Graft.app goes to the Trash, so you can put it back.
- Graft never installs while it's working (a build, an install, an App Store
  download and so on). It waits until that's done, or until you quit.
- If you restart, log out or shut down with an update waiting, Graft installs
  it the next time you quit.
- If an install is interrupted, Graft tries again; you don't need to do
  anything.
- Your config, apps and builds carry over, and so does your App Store
  sign-in.
- The Terminal command points into the app, so it updates too.
- The check and the download send nothing that identifies you or your Mac.
  [What Graft connects to](../network.md) shows what they send.

## Settings › Updates

Settings › Updates has three switches, all on to start with:
- **Check for Graft updates automatically** is the daily check. With it off, Help ›
  Check for Updates… still asks when you choose it.
- **Download and install updates automatically** is the background download.
  With it off, the banner offers **Update Graft**, which downloads, checks
  and restarts when you choose it.
- **Check apps for updates automatically** is the daily check of your apps
  and their tweaks, not of Graft. Its line says what it sends: "Daily and
  after changes. Sends bundle IDs to Apple and tweak IDs to canister.me,
  never your Apple ID or a Mac ID." Its tooltip lists when it checks: once a
  day; after each download, build, tweak update, update or change to an app's
  options or tweaks; and when Graft finds a device that an update waits
  for, at most every 10 minutes. With it off, Graft checks only when you
  click **Check for updates now**, below it. See
  [Updating your apps](building-and-delivery.md#updating-your-apps).

## When Graft can't update itself

Graft can't update itself when it runs straight from Downloads (macOS runs a
read-only copy of an app it hasn't moved), or from a folder your account
can't change. The banner then says so and links to
[GitHub Releases](https://github.com/GreenglassT/Graft/releases): download the
new `Graft.zip` (or `Graft-Intel.zip`) there and replace the `Graft.app` in
`/Applications`.

If an update can't be installed, Graft keeps the version you have, says so the
next time it opens, and writes what happened to
`~/Library/Logs/Graft/update.log`.

## In Terminal

`graft --check-update` asks GitHub whether a newer Graft is out, and downloads
nothing. `graft --download-update` downloads it into Graft's cache and checks
it, and installs nothing.

With `--json`, `--check-update` prints one `update-check` event. If a download
has found that the latest release needs a newer macOS than your Mac has, its
`update_available` is false and `needs_macos` names that macOS ("15.0");
otherwise `needs_macos` is null.

## What's new

Help › What's New… shows what changed in the latest release. It also opens
by itself once, the first time a new version of Graft starts, on the newest
release; **Show earlier releases** adds the ones since the version you used
before. The
[Changelog](../../CHANGELOG.md) has every release.

![The What's New window showing the newest release's notes, starting with Settings' account line on a free Apple ID.](img/whats-new.png "Help › What's New…")
