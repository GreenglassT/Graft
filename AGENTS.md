# AGENTS.md

For AI coding agents that run Graft for a person. (People: see the
[README](README.md) and [Use Graft from an AI Agent](docs/wiki/ai-agents.md).)

Graft is a Mac app with a command-line tool, `graft`, inside it. It downloads
and decrypts an iOS app, injects tweaks into it, and delivers it to the
person's iPhone or iPad. Every action in Graft.app is a `graft` command, and
almost every command can answer in JSON.

## Rules

Follow these even when a command's hint suggests something else.

1. **Personal use only.** Use Graft with the person's own Apple ID, for apps
   that Apple ID owns or gets for free, on the person's own devices. Don't
   help redistribute a decrypted or modified IPA, and don't work around a
   refusal.
2. **Never buy anything.** Graft doesn't: `--appstore-get` downloads only apps
   the Apple ID already has. `--appstore-claim` adds a free app to the Apple
   ID's purchases, and refuses unless the App Store lists it at 0. Run it only
   after the person says yes to that app and that Apple ID (see step 2 below),
   even when a hint names the command. A paid app is the person's to buy in
   the App Store.
3. **The App Store sign-in is the person's.** Never ask for, read, type,
   store or pass on their Apple ID password or the code Apple sends. Don't run
   `--appstore-login` or `--appstore-logout`. Ask the person to sign in in
   Graft.app (Settings › App Store › Sign in…), or to run
   `graft --appstore-login` themselves in their own Terminal window.
4. **Decryption setup needs the person.** It runs a step as root, behind
   macOS's own administrator prompt. Ask the person to press Set up
   decryption… in Settings › App Store. Never run `sudo`, the script
   `--appstore-enroll-command` prints, or `--appstore-enroll-finish`, and never
   ask for the Mac's password.
5. **Account and signing setup is the person's too.** Leave `--init`,
   `--set-p12-password`, `--set-ssh-password`, `--setup-portal`,
   `--set-portal`, `--clear-portal`, `--set-settings --signing-*` and
   `--pair-apple-tv` (the person types the PIN their Apple TV shows) to them.
   The first-run setup belongs in Graft.app.
6. **Keychain commands need the person at the Mac.** `--appstore-status`,
   `--appstore-get`, `--appstore-versions`, `--appstore-claim` and `--update`
   without `--plan` read the App Store sign-in from the login keychain. On a
   paid account, `--check`, builds, `--update` without `--plan` and
   `--lc-install` read the `.p12` password there. On a free Apple ID set up
   for Apple TV, a build of an Apple TV app, `--update` without `--plan`,
   `--resign-tv`, and a `--reinstall-build` of one whose profile has ended
   sign with the person's Xcode signing key in the login keychain, through
   Xcode (its build of a small project) and `codesign`. `--decrypt-check`,
   `--decrypt` and `--decrypt-frontmost` read a device's root SSH password
   there, and log in to that device as root with it (or with the key
   `GRAFT_SSH_KEY` names). If macOS shows a dialog,
   stop and say which command caused it. Never answer or dismiss it for the
   person, and don't run `security` yourself.
7. **Device commands change the person's real phone or tablet.** Say which
   device (from `--devices`) and what will change, and get a yes, before a
   build without `--skip-install`, `--update` without `--plan`,
   `--reinstall-build`, `--resign-tv`, `--lc-install`, `--lc-push-cert`,
   `--lc-clean`, `--decrypt`, `--decrypt-frontmost`, `--jit`, `--jit-prepare` or
   `--jit-remove-ddi`. `--update` installs each app on
   every device it's on: its plan (`--update … --plan`) lists them as
   `targets`, so name each device that will install (`install: true`) and
   what will change, and the ones that are waiting or blocked, in the one
   question. `--update` never buys or claims an app and never lets go of a
   hold, so neither needs a question of its own. `--with-affected` also
   installs the other apps that share an updated tweak: name them, and their
   devices, in the same question.
   `--install-to-mac` installs on this Mac, under PlayCover: ask first too.
   Never run the `steps` in `--decrypt-check`'s `frida_server_setup`
   yourself, even with a yes: they install software as root on the person's
   device. Show them to the person, who runs them.
   `--jit` closes the app if it's open and opens it again (unsaved work in it
   is lost), and may set up Apple's developer disk image on the device, which
   stays there until the device restarts (on iOS 27, until it's removed).
   Name the device and the app, and get a yes. For an app delivered to
   LiveContainer, the person first sets Multitask to Yes for it in
   LiveContainer (touch and hold the app, tap Settings), closes it if it's
   already open there (swipes it away in the App Switcher: Graft attaches
   only to one that starts while it watches), and taps it there once
   `--jit` is watching for it, at `jit-step` {step: "watch", status:
   "start"}; a tap before that is missed. Ask them to, and tell them when.
   Don't wait for `jit-waiting`: it comes only after Graft has attached to
   the app the tap started.
8. **Ask before removing anything:** `--remove-app`, `--forget-device`, `--detach-tweak`,
   `--delete-tweak`, `--delete-staged`, `--remove-repo` and `--prune-builds`.
   `--drop-update-target` too: it changes no device and reads no keychain,
   but `--update` then stops installing that app on that device, so it's
   safe to run once the person says yes.
9. **Updates and Graft's own data are the person's.** Don't run
   `--download-update` or `--install-update`: Graft.app updates itself, and
   an install quits and replaces it. Never run `--remove-data --items …`
   unless the person asks for that exact removal; it deletes their settings,
   sign-in or saved passwords. `--remove-data` on its own only lists, and is
   safe.
10. **A tweak update Graft can't verify needs the person's yes.** It comes
   from a source not on record for that tweak, one without HTTPS, or one that
   lists no checksum, so it's what lets another repo's build into their apps.
   Pass `--trust-tweak <confirm_key>` (with `--update` or `--update-tweak`)
   only after the person says yes to that tweak, that version, from that
   `source`, told its `unverified_reason`; never to make a refusal go away.
   The key is for exactly that update: if it changes, Graft refuses it, and
   you ask again.

These report, change nothing on a device or an account, and are safe to run
without asking: `--version`, `--describe`, `--help`, `--list`, `--tweaks`,
`--repos`, `--staged-ipas`, `--cached-ipa`, `--inspect-ipa`, `--builds`, `--delivery-state`,
`--settings`, `--appstore-search`, `--appstore-check`, `--appstore-versions`, `--update --plan` (with or without `--quick`),
`--search`, `--devices`, `--lc-status`, `--jit-check`, `--reconcile`, `--check-update`, `--xcode-tv-status`,
`--remove-data` (listing only, without `--items`), and a build or a `--jit`
with `--dry-run`. The steps below that change only Graft's own files (`--add-app`,
`--appstore-get` for an app the Apple ID has, `--provide-ipa`, `--fetch`,
`--attach-tweak`) need no yes beyond the person's request, with one
exception: if `--appstore-check` shows `held_version`, ask before a plain
`--appstore-get`; it lets go of the hold. Several commands go online;
[What Graft connects to](docs/network.md) lists where.

## Find the CLI

1. `graft` on the PATH, when it's Graft.app's own. Settings › Command-line
   tool › Install graft for Terminal links it into `~/.local/bin/graft`;
   `ls -l "$(command -v graft)"` shows where it points.
2. Otherwise, Graft.app's copy by its full path, `Contents/Helpers/graft`
   inside the app: `/Applications/Graft.app/Contents/Helpers/graft`.

Run `graft --version` first. If it prints a 1.x version, or the `graft` isn't
Graft.app's own (a pipx install, say), use Graft.app's copy. If a command
exits 2 with "config file not found", ask the person to open Graft.app and
finish its first run.

## JSON and --describe

- Add `--json` to every command. stdout is then one JSON object per line,
  each with a `type`. Narration, warnings and errors go to stderr.
- `graft --describe` prints the contract as one JSON object: `flags` (every
  flag), `events` (every event `type`), `stages` (a build's stage names),
  `app_option_fields`, `setting_fields`, and for the advanced app options
  (step 4b) `app_option_targets` (which builds use each field),
  `info_plist_keys`, `info_plist_add_menu`, `info_plist_other_key_notes` and
  `info_plist_reserved`. Check a flag there before you use one this file
  doesn't show. `graft --help` explains each flag, but doesn't
  list `--describe`.
- Not in events: `--version`, `--describe` (always JSON), `--build-log` (a
  saved JSON Lines log, as it is), `--reveal-build` (prints nothing), and the
  setup and password prompts, which are the person's anyway.

## The workflow

The examples use `example` as the app's name in Graft, `com.example.sometweak`
as a tweak's package id, and `<UDID>` for a device.

### 0. Check the setup

```bash
graft --check --json      # preflight-check rows, then preflight-end {ok_count, fail_count, account}
graft --list --json       # account {account: "free" or "paid"}, then app and delivery-state per app
graft --devices --json    # device {udid, name, model, is_default, livecontainer_bundle_id, livecontainer_known, developer_mode, device_class, os_version, reachable}, device-seen for ones not connected, then devices-end
```

A failing `preflight-check` row carries a `hint`. A row with `info: true`
reports a fact and doesn't fail: a free account, or no device connected right
now (its `detail` starts "not connected"). A build that installs still needs
a device. A `free` account delivers only into LiveContainer, which must
already be on the device.

### 1. Add an app

```bash
graft --appstore-search "Example App" --json
graft --add-app https://apps.apple.com/app/id123456789 --delivery livecontainer --json
```

- Each `appstore-search-result` has `track_id`, `bundle_id`, `name`,
  `developer`, `price` and `configured_as`: the name of an app already in
  Graft with that bundle id, or null. If it isn't null, use that app; adding
  it again makes a second entry.
- `--add-app` takes the App Store URL or the numeric track id. Its
  `app-added` event gives `name`, the app's name in Graft, which `--app` and
  the build take.
- `--delivery sideload` needs a paid Apple Developer account.

To add an app from an IPA the person gives you:

```bash
graft --inspect-ipa ~/Downloads/Example.ipa --json                   # ipa-info, changes nothing
graft --add-app-manual --provide-ipa ~/Downloads/Example.ipa --json  # app-added, then ipa-provided
```

- `--inspect-ipa` says what the IPA is, the name an add would give it
  (`suggested_name`) and whether an app already has its bundle id
  (`configured_as`). If one does, give that app the IPA with
  `--provide-ipa <path> --app <configured_as>` instead of adding a second
  entry, unless `bundle_id_case_differs` is true. A file Graft can't use is
  `ok` false with a `reason`, then exit 14.
- `--add-app-manual --provide-ipa` takes the name and bundle id from the
  IPA; `--name`, `--display-name` and `--delivery` still apply. If the add
  succeeds and staging fails, the app is in Graft: retry with the command
  the error's hint gives (`--provide-ipa <path> --app <name>`, with the same
  `--hold` or `--allow-unverified`), and don't add it again.
- One verb per command: two are refused (exit 2), except `--add-app-manual`
  with `--provide-ipa`.

### 2. Get the IPA

From the App Store:

```bash
graft --appstore-status --json             # ipatool.signed_in, ipatool.email, unfairplay.enrolled
graft --appstore-get --app example --json
```

- If `ipatool.signed_in` or `unfairplay.enrolled` isn't true, stop and ask
  the person (rules 3 and 4). `--appstore-check`, which reads no keychain,
  says the same from files alone: its `setup_missing` is "decryption isn't
  set up on this Mac", "not signed in to the App Store", or null.
- A get emits `appstore-stage` (`download`, `decrypt`, `stage`) and ends with
  `ipa-provided` {bundle_id, version, filename}. If what it would get is
  already staged, it emits `appstore-already-staged` and downloads nothing;
  `--again` downloads it anyway. For a plain get that's the current version
  as `<bundle id>_<version>.ipa`. For a `--version-id` get it's that build's
  own file, or the plain file only while no other build of that number has
  been listed: with a twin listed, it downloads.
- `appstore-refused` with `reason: "needs-license"` means the Apple ID
  doesn't have the app. With `price` 0, ask the person whether to add it to
  the purchases of the Apple ID in `ipatool.email`, at no cost. Only on a
  yes, run `graft --appstore-claim --app example --json` (it ends with
  `appstore-claimed`), then the get again. With a price above 0, stop: the
  person can buy it in the App Store with the same Apple ID.
- For an older version, `graft --appstore-versions --app example --json`
  lists `appstore-release` {external_id, version, release_date} newest first,
  then `appstore-releases-end`; `version` is null until read (`--offset`
  reads the next page). `--appstore-get --app example --version-id <id>`
  gets that one and holds the app at it (`appstore-hold`): its builds use it
  until a plain `--appstore-get`, which lets go. A `preferred_version` the
  person set by hand is a hold too, and `--appstore-check` shows either as
  `held_version`: ask before a plain get lets go of it. A hold by `--version-id`
  also names the build (`appstore-hold`'s `version_id`, `--appstore-check`'s
  `held_version_id`, and `held_build` {number, count} when the App Store has
  more than one build of that number); its builds use only that build's file,
  `<bundle id>_<version>_<version id>.ipa`. `--set-app-options --app example
  --preferred-version <v>` holds `<v>` by version, which lets go of a build.
- `reason: "unverified"` means UnfairPlay couldn't verify the decrypt.
  `--allow-unverified` stages it anyway, and the app may crash at launch: ask
  first.
- The first App Store action on a Mac downloads about 320 MB and can take
  several minutes.

From a decrypted IPA the person gives you:

```bash
graft --provide-ipa ~/Downloads/Example.ipa --app example --json   # ipa-provided
```

- If the app is held by build (`held_version_id` on `--appstore-check`) at the
  version this IPA is, nothing says the IPA is that build. The hold becomes
  one by version, so builds use this IPA: `appstore-hold` with `version_id`
  null, and a warning. `--decrypt` does the same for every app of its bundle
  id. Tell the person; a `--version-id` get of that build holds it by build
  again.
- `--hold` beside it holds the app at the IPA's version, so builds use it
  even when a newer copy is staged (`appstore-hold`). Ask the person first,
  as for any hold.

From a jailbroken iPhone or iPad, before a `--decrypt` (rule 7):

```bash
graft --jailbreak-probe --json   # jailbreak-probe
graft --decrypt-check --json     # decrypt-check
```

- `jailbreak-probe` {device, ssh_banner, jailbroken, reason, checked_at}
  says whether an SSH server answers on the device, which a stock iPhone or
  iPad doesn't have. It's read only, with no login and no password.
  - `jailbroken`: true when an SSH server answered, false when the device
    was reached and none did (or it refused port 22), and null when Graft
    couldn't ask. Null means unknown, not "not jailbroken".
  - `reason`: why Graft couldn't ask, when `jailbroken` is null: `no_tunnel`
    (no connection to the device through usbmux: it isn't connected over
    USB, or usbmuxd didn't answer). It's null otherwise.
  - `ssh_banner`: the server's identification line, which starts with
    `SSH-`; null when none answered.
  - `checked_at` is UTC, ending in `Z`.
- `decrypt-check` says whether a dump could run now, and what's in the way.
  It changes nothing on the device, but it isn't read only: it logs in to
  the device as root over SSH, with the root password stored in the login
  keychain or the key `GRAFT_SSH_KEY` names, so rule 6 applies.
  - `summary`: one line of at most 150 characters, "Ready" or what's in the
    way and a short fix.
  - `checks[]` {key, label, ok, detail, fix, blocking, reason}. `reason` is
    set only on the `ssh` check when it fails: `no_server`,
    `login_rejected` (the stored root password was refused),
    `key_rejected` (the key `GRAFT_SSH_KEY` names was refused; its fix is
    the key, not a password) or `no_password`. It's null when the check
    passes.
  - `backends[]` {name, usable, reason, note, proven}. `proven` is false
    only when the device's frida-server major is known and that pair hasn't
    dumped an app on a real device.
  - `jailbreak_type`: `rootless`, `rootful` or null. It comes from
    frida-server's own path when frida can name it; otherwise from the SSH
    login the check already makes, with the stored root password or the key
    (`/var/jb` present means rootless). It's null when neither could say,
    as when no password or key was entered.
  - `frida_server_setup`: {deb, sha256, tested, steps[]} when
    `jailbreak_type` is known and the device is known not to run the
    frida-server that has dumped (16.6.6): its version, read over SSH, is
    another one, or its version couldn't be read and no frida-server answered
    at all (none is installed, or it has stopped). It's null otherwise,
    including when frida-server answered and only its exact version couldn't
    be read. `steps` are shell lines for the person to run; Graft doesn't run
    them, and you never do (rule 7). `tested` is false for a deb never
    installed on a real device.
  - The steps reach the device with `graft --usbmux-connect <UDID> 22` as
    ssh's ProxyCommand. It relays its stdin and stdout to that one port on
    that one device, over USB through usbmux, until either side closes, and
    reads and writes nothing else: no file, no keychain, no other port or
    device. ssh runs it; you have no reason to.

To save the IPA builds use, whichever way it was staged:

```bash
graft example --save-ipa <path>.ipa --json   # ipa-saved
```

- It saves the staged IPA `--cached-ipa` names, a hold honored: decrypted,
  unsigned, no tweaks, no account data. If the staged IPA still holds that
  data, Graft takes it out of the staged file first, with a warning, as a
  build does; otherwise it's saved byte for byte. It writes
  only where asked, and ends with `ipa-saved` {path, version, bundle_id,
  size, sha256}. Save it only where the person asks, and don't send the
  file anywhere (rule 1).
- It refuses an IPA that's still encrypted (exit 5), and a file already at
  the path (exit 2): ask before adding `--overwrite`. When Graft can't tell
  whether the IPA is encrypted, it saves it with a warning: pass that on.

### 3. Find and fetch tweaks

```bash
graft --search "some tweak" --json              # canister-result {package_id, name, version, repository_id, ...}, canister-search-end
graft --fetch com.example.sometweak --fetch-repository <repository_id> --json   # canister-fetch-end {ok, filename, path}
graft --tweaks --json                           # the tweaks library
```

Pass the result's `repository_id` as `--fetch-repository`: the fetch then takes
only that repository's build, the one the result showed. Without it, a fetch by
package id that more than one Canister repository lists downloads nothing and
exits 2, naming each repository and its address: ask the person which one,
then pass it.

From an APT repository the person added, `graft --repo-packages <URL> --json`
lists `repo-package` events with `download_url` and `sha256`; fetch one with
`graft --fetch <download_url> --fetch-sha <sha256> --json`. Add a repository
only when the person gives you its URL (`--add-repo <URL>`). Use rootless
tweaks; RootHide builds don't load outside a jailbreak.

Graft names the file itself, `<package id>_<version>[_<architecture>].deb`,
from the .deb's own control file. A fetch exits 9 when the download isn't a
.deb (or, by package id, isn't that package), or when a different file of that
name is already in the library; it never replaces one. It records where the
tweak came from (the Canister repository, or the added repo a URL is under),
and the tweak's updates come only from there.

### 4. Attach them

```bash
graft --attach-tweak some-tweak.deb --app example --json    # tweak-attached {tweaks}
```

Use the `filename` from `canister-fetch-end`.

### 4b. Change how the app is built

```bash
graft --set-app-options --app example --app-version 99.0 --json   # app-updated {name, changed}
graft --set-app-options --app example --info-plist '{"UIRequiresFullScreen": true}' --json
graft --set-app-options --app example --icon ~/Pictures/example.png --json
```

- Change these only when the person asks. They're saved with the app and
  applied on every build, App Store updates included.
- `--describe`'s `app_option_targets` says which builds use each field. A
  save for an app whose delivery doesn't use one succeeds, with a `log`
  warning saying why; so does an Info.plist key that does nothing there.
  Tell the person what it says.
- `--info-plist` and `--export-entitlements` take a JSON object and replace
  the whole list; `'{}'` clears it. `info_plist_reserved` lists the keys
  Graft refuses and the option to use instead.
- `--export-fakesign` and `--export-entitlements` are used only by
  `--export-ipa`.
- A changed option makes the app's `delivery-state` `stale`. The next build
  or `--update` applies it.
- A Sideload build for a device on an older iOS than the app needs stops
  before building: its `build-end` error says which iOS the app needs.

### 5. Build and deliver

```bash
graft example --dry-run --json           # what would happen; changes nothing
graft example --json                     # build, then deliver to the default device
graft example --device <UDID> --json     # to another device
```

Pass `--device` for the device you named to the person (rule 7), so the
build goes where they said yes to, whatever else is plugged in. With no
`--device`, a build goes to the default device when it's connected, else to
the only device connected. With several connected and none of them the
default, it stops before building with "several devices are connected: pick
one" (exit 22): ask the person which (from `--devices`), then pass
`--device`. A `--device` that isn't connected stops it before building too
("requested device … not connected"). When a build goes somewhere other than
the default, a `log` event with `source: "graft"` says where and why. A
build signed with a profile Graft makes, or `--lc-install`, to a device that
isn't registered in the person's developer account stops with "… isn't
registered in your developer account": that's theirs to add at
developer.apple.com. Graft never registers a device, with one exception:
with a free Apple ID, Xcode registers the Apple TV in the person's own free
team when Graft runs Xcode's build for that TV (see Apple TV through the
person's own Xcode, below). Graft itself still registers none.

- A build emits `build-start`, a `stage` event {name, status} at the start
  and end of each stage, then exactly one `build-end` {app, ok, stopped,
  elapsed_seconds, error}. A failed one that stopped at a step only the
  person can take also has `next_step` (`developer-mode`, below; and
  `extensions-over-limit` for an Apple TV app through Xcode).
- LiveContainer delivery puts the IPA in LiveContainer's Documents on the
  device. The person then opens LiveContainer and imports it: tell them so.
  You can't do that step, and Graft can't see it.
- A build signed with a development profile stops before building when the
  device (iOS 16 or later) has Developer Mode off: its `build-end` error says
  so, with the hint, and it has `next_step: "developer-mode"` (a field
  `build-end` has only then; every `--builds` row has `next_step`, null for
  any other build). It isn't a failure to fix: tell the person the hint's
  steps, then build again. A real build first makes the switch appear in Settings;
  a dry run doesn't. Only the person can turn it on (Settings › Privacy &
  Security › Developer Mode, then confirm after the device restarts).
  `graft --device-info --json` reports it as `developer_mode`: true, false,
  or null before iOS 16 or when it couldn't be read. `--devices` carries the
  last reading as `developer_mode` without asking the device, and `--check`
  has a Developer Mode row for each connected device when an app needs it. `--list` says which apps
  need it, as `needs_developer_mode` on each `app`.
- `--skip-install` builds without touching the device.
- `graft example --export-ipa <path>.ipa --json` builds as far as injecting
  the tweaks and saves that IPA at the path, for the person's on-device
  signer or TrollStore. It's unsigned unless the app's export options say
  otherwise: fakesigned when `export_fakesign` is on, and its main binary
  signed ad hoc with the entitlements when `export_entitlements` has any
  (`ipa-exported`'s `fakesigned` and `signed_with_entitlements`). It never
  signs with the person's certificate and touches no device, and its last
  event before `build-end` is `ipa-exported` {path, size_bytes, fakesigned,
  signed_with_entitlements}.
  Save it only where the person asks, and don't send the file anywhere (rule
  1). It refuses a file already at the path; ask before adding
  `--overwrite`, which replaces it.
- A failed export's `build-end` says why in `reason`: `exists` (exit 2; ask
  before `--overwrite`), `bad-destination` (2: a folder, a missing folder,
  one of Graft's own, or a `~name` path for a user this Mac doesn't have), `unwritable`, `no-space` or `write-failed` (1: ask the
  person for another folder, or to free space), or `no-ipa` (4: get the IPA,
  step 2). It's null for any other failure, which the exit status describes
  as for a build.

### 6. Check status

```bash
graft --delivery-state --app example --json   # delivery-state {kind, summary, reasons}
graft --reconcile --app example --json        # looks on the device first, then reports
graft --builds --builds-app example --json    # build-record {id, success, error, next_step, ...}
graft --appstore-check --json                 # appstore-version: App Store version vs. the staged IPA
graft --tweak-updates --json                  # tweak-update: newer published versions
```

Each `tweak-update` has `source` (where its newer version comes from: the
tweak's own repo or Canister repository) and `verified`, with
`unverified_reason` when it isn't, and `confirm_key`, what `--trust-tweak`
takes for exactly that update (rule 10).

`kind` is `current` (matches the last delivery), `stale` (something changed;
`reasons` says what), `never` or `unknown`. `--reconcile` emits
`reconcile-checked` {app, udid, device_name, found} before an app's
`delivery-state` once a device answered; with none, no device was checked,
and a `log` warning says why when there's a reason to give.

### 7. Bring apps up to date

```bash
graft --update --all --plan --json    # update-plan: what would change, per app and device; changes nothing
graft --update example --json         # after a yes: its tweaks, the App Store get, then build and install
graft --drop-update-target example --device <UDID> --json   # after a yes: stop updating it on a device that's gone
```

- `update-plan` has one entry per app: `store` {from, to, skipped_reason,
  lookup_failed} (a get is planned when `to` is set and `skipped_reason`
  isn't), `tweaks`
  (each with `from`, `to`, `unchecked`, `lookup_failed`, `stale_index`,
  `lookup_error`, `also_affects`, `source`, `verified`, `unverified_reason`,
  `confirmed`, `confirm_key`,
  `trust_changed` and `checksum`: true when its source lists a SHA-256 for
  the download, false when it lists none, so a confirmation binds only its
  URL, and null when there's nothing to download), `needs_confirmation`,
  `install`, `install_skipped_reason`, `manual_install`, `targets`,
  `blocked_reason`, `readiness_note`, `nothing_to_do`, `actionable`
  (there's something to do now, on a device that can take it) and
  `attached_tweaks` (every tweak attached to the app, {filename,
  package_id, version}, from the config and the library's files: `tweaks`
  lists only those with something to say). Ask with the
  plan in hand (rule 7). The plan's `checks_failed` is true when it asked the
  App Store and canister.me and neither answered, as when offline: every app
  then looks up to date, and isn't known to be. Say so, and ask again later.
  When only one didn't answer, `checks_failed` is false. An `unchecked`
  tweak says why, with exactly one of these: `lookup_failed` is true when
  canister.me couldn't be asked for it now (no answer, "try again later",
  or a page from something in between, such as a Cloudflare challenge);
  `stale_index` is true when its repo's index is over a day old
  (`--repo-packages` fetches it again); `lookup_error` is set when
  canister.me answered with something that can't be used, and says what,
  such as "canister.me no longer has the repository …". Asking again soon
  changes only the first.
  `store.skipped_reason` "couldn't check the App Store" means the lookup
  failed or the App Store doesn't list the app; `store.lookup_failed` is
  true only when it couldn't be asked now (no answer, as when offline,
  Apple's rate limit, or a server error), not when Apple refused the
  request. Without an answer, `skipped_reason` is this Mac's own reason
  when there is one (a hold, the App Store's setup, a refused version),
  and "couldn't check the App Store" only otherwise. Neither part is known
  to be up to date.
- A tweak's newer build comes only from its own `source`. One that isn't
  `verified` is `confirmed` only when the plan was made with `--trust-tweak`
  and its `confirm_key`; until then it isn't part of the update, and the app
  has `needs_confirmation`. On its own it's nothing to do: `--update` leaves
  the app out. `unverified_reason` says why:
  - "source not confirmed yet: …": a tweak from before Graft 2.3.1, or whose
    record was lost. Graft found where it most likely came from, and asks
    once; after a confirmed update, that source is on record.
  - "source unknown: …": no index lists the file, or several do.
  - "its source moved from … to …": the Canister repository on record now
    points somewhere else.
  - "… doesn't use HTTPS" or "… lists no checksum for …".

  Ask the person (rule 10), then pass `--trust-tweak <confirm_key>` to both
  the plan and the update. A `confirm_key` is for one update: the source, the
  version and its builds. If the update changed since (a new version, build
  or source), the plan says `trust_changed`, and `--update` fails that app
  before doing anything for it, with "… changed since you confirmed it: it's
  now …". Show the person the new plan and ask again.
- `targets` is every device the app was installed on, the default first,
  then by name: {udid, device_name, delivery, lc_bundle_id, install,
  install_skipped_reason, manual_install, kind, connected, waiting,
  blocked_reason, readiness, readiness_note}. `kind` (the delivery state) and
  `connected` are there for every device; `waiting` and the readiness fields
  only for one with something to do. An update never installs anywhere
  else. A device that isn't connected is `waiting` ("iPad mini isn't
  connected. Connect it to install this update.") and the others still
  install; it installs on a later run, once connected. An app is blocked only when none
  of its devices with something to do can take it.
- A device that's gone (sold, retired, reset) waits forever. With the
  person's yes, `--drop-update-target APP --device UDID` stops updating that
  app there until it's installed there again; it emits
  `update-target-dropped` {app, udid, device_name}, and exits 2 with "<app>
  isn't on that device" for a device the app was never installed on.
- An update runs the tweak updates first, then each app's get, one build,
  and an install on each device in turn: the build's own on the first, then
  the same build on each other one. `update-step` says which step starts,
  ends or is skipped (`install` once per device, with its `udid`,
  `device_name` and `waiting`), and the get's and the build's own events
  come through as they do on their own. Each later device's install has its
  own `build-start` and `build-end`, unless its device isn't connected by
  then: that install is skipped, with `waiting` true. A device unplugged
  during its build or install ends that `build-end` with `waiting` true and
  the waiting sentence as `error`: it waits, as its `update-step` says.
- One device's failure doesn't stop the others. A device that refuses the
  build before it starts (Developer Mode off, or a file of the same name in
  its LiveContainer that Graft didn't put there) fails alone, and the build
  goes to the next device.
- A get refused with `needs-license` stops that app ("your Apple ID doesn't
  have this app"). An update never claims it: for a free app, follow step 2
  with the person's yes, then run `--update` again.
- `--update` again resumes where a run failed or was stopped, and installs
  only on the devices where the app isn't up to date.
- LiveContainer delivery ends as a build's does: the person imports the IPA
  in LiveContainer.

### 8. Open an app with JIT

```bash
graft --jit-check --app example --device <UDID> --json   # jit-check: changes nothing on the device
graft --jit --app example --device <UDID> --json         # after a yes (rule 7)
```

- `jit-check` {udid, device_name, reachable, ios_version, product_type,
  connection, developer_mode, ddi, ddi_persists, ddi_ours, ddi_set_up_at,
  txm, txm_source, ios_untested, ready, summary, checks[] {key, label, ok,
  detail, fix, blocking}, app {name, bundle_id, delivery, installed,
  get_task_allow, get_task_allow_source, protocol_seen, protocol_tested,
  opened_before, lc_bundle_id}}. `txm` true means apps on the device get JIT only by
  asking for it; null means Graft can't tell, and `--jit` waits as if
  true. `protocol_seen` says whether the app's code holds a request
  ("universal", "legacy", "both", "none"); `protocol_tested` false means
  that way of asking hasn't passed a test on a device yet.
- `reachable` false with `connection` "usb" or "network" is a device
  usbmuxd lists that Graft couldn't read, such as one that's locked,
  doesn't trust this Mac, or was too slow to answer. Its `ios_version`, `ddi`,
  `ddi_persists`, `txm` and `app.installed` are then null and `ready` is
  false, and a `reachable` check ("Unlocked and trusted", blocking) gives
  why as its `detail` and what to do as its `fix`, such as "Unlock it, then
  try again." or "Unplug it and plug it back in, then tap Trust when it
  asks.": pass that on. `connection` null means it isn't connected.
- `--jit` emits `jit-step` {step, status, detail, phase, bytes,
  total_bytes}, `jit-attached` {pid, process, mode, txm}, `jit-waiting`
  {for}, `jit-request` {kind, address, size, ok}, `jit-region` {address,
  size, pages, pages_done, seconds}, `jit-stopping` {waiting_for_request},
  and `jit-end` last {app, bundle_id, udid, device_name, ok, stopped, txm,
  mode, asked, regions, prepared_bytes, let_go_by, elapsed_seconds, error,
  hint, failure, next_step}.
- On a device with `txm` true, `--jit` may run as long as the person uses
  the app: don't wait on it as you would on a build. `jit-waiting` means
  Graft has attached and the app hasn't asked yet. A Stop (SIGTERM) or
  Ctrl-C lets go of the app; if it asks for JIT after that, it closes.
- `--jit-wait SECONDS`, a number above 0, sets a limit. Past it Graft lets
  go, and `jit-end`'s `failure` is `wait-cap` when the app never asked
  ("… didn't ask for JIT within 10 minutes") or `wait-cap-answered` when
  Graft had answered it ("Graft answered …'s request for JIT, then stopped
  waiting after 10 minutes"). The limit reads in seconds, minutes or hours.
- For an app in LiveContainer, `jit-step` {step: "watch", status: "start"}
  is when the person taps it in LiveContainer (rule 7); `jit-waiting` comes
  only after the attach. Without a tap, the run ends `lc-no-process` after
  2 minutes.
- `--jit`, `--jit-prepare` and `--jit-remove-ddi` take one lock per device
  before anything reaches it: a second one on that device stops at once
  ("Graft is already opening an app with JIT on …", or "setting up" /
  "removing the developer disk image", whichever holds it; exit 23;
  `--jit`'s `jit-end` has `failure` `busy`), before any Trust prompt or Developer
  Mode's switch. `--bundle-id com.apple.*` is refused (exit 2) before
  anything reaches the device: those are parts of iOS.
- `--jit`, `--jit-check`, `--jit-prepare` and `--jit-remove-ddi` refuse a
  paired Apple TV as `--device` with exit 2 and "Open with JIT is for an
  iPhone or iPad."
- `--jit --dry-run` checks and emits `jit-plan` {udid, device_name, app,
  bundle_id, route, ddi, mode, txm}. It reads the device as `--jit-check`
  does: it doesn't pair, so it never shows the Trust prompt, it takes no
  lock, and it changes nothing on the device, so it's on the safe list. A
  refusal ends in `jit-end`, as `--jit`'s do: a device that doesn't trust
  this Mac, or is locked, is `not-paired`.
- `failure` names the rule: `already-debugged` means the app is still held
  by an earlier session (closing it in the App Switcher clears it);
  `link-dropped` means the cable came out; `app-exited` that it closed
  before asking; `lc-no-process` that nothing started in LiveContainer
  within 2 minutes. `not-paired` means a device on the cable that's locked
  or doesn't trust this Mac, and its `hint` says what to do (one that
  didn't answer in time is `tunnel-failed`); such a device is never
  `needs-usb`, which means it isn't on the cable. `ddi-not-ours` means
  that, on iOS 27, another tool's developer disk image is installed and not
  in use: Graft leaves it alone, and the person removes it with the tool
  that set it up.
- A request to run a script of the app's own (`app-script`) or a command
  Graft doesn't know (`unknown-command`) is a `log` warning once per
  session, at the first, and once more as the session ends with the total
  if it came again ("… 5 times in all"). Each is still its own
  `jit-request`.
- `--jit-remove-ddi` removes only the disk image Graft itself set up
  (`ddi_ours`), and only on a device that keeps it until it's removed
  (iOS 27; earlier iOS takes it off at a restart): otherwise
  `jit-ddi-removed` {udid, removed: false, reason} says why, and for a
  device Graft couldn't read, "Graft couldn't read this device (…). …".
  On iOS 27 the device reports nothing that tells one setup of the image
  from another, so `ddi_ours` there means Graft's record says it set one up
  on that device, and the device reports the same version for it; another
  tool that sets up the same version again reads as Graft's. With no
  record, or another version, the reason starts "Graft can't tell whether
  the developer disk image on this device is the one it set up", and Graft
  leaves it. Earlier iOS goes by the signature the device reports.
  `ddi_set_up_at` is when Graft set up the image that's `ddi_ours` (UTC,
  ending in `Z`), and null otherwise. `--jit-prepare` sets it up ahead
  (`jit-prepared` {udid, ddi, developer_mode, steps}).
- A `--jit` that waits stops itself, as a Stop, if whatever started it goes
  away.

## Apple TV

With a paid account, Graft builds tvOS apps from a decrypted IPA and
installs them on a paired Apple TV over Wi-Fi ([Apple TV](docs/wiki/apple-tv.md)).

- **Pairing needs the person at the TV.** The TV shows a PIN that only the
  person can read. Ask them to choose Add Apple TV… in Graft's
  Settings › Apple TV, or to run `graft --pair-apple-tv` in their own
  Terminal window. Never run it yourself and never send a PIN: it goes on
  stdin, typed by them.
- `--devices` lists each paired Apple TV with `device_class: "appletv"`,
  `os_version` (its tvOS), `ios_version: null` and `reachable` (false when it
  didn't answer a 2-second browse; it's still paired). Every device says its
  `device_class` (`iphone`, `ipad`, `ipod`, `appletv`).
- An app's `platform` (`--list`) is `ios` or `tvos`. A tvOS app builds only
  for Apple TVs, is Sideload only, takes no tweaks, and has no App Store
  steps: `--appstore-get`, `--appstore-versions` and `--appstore-claim`
  refuse it, and `--update` never looks it up. Its newer version comes from
  `--provide-ipa`, which refuses an IPA of the other platform.
- Builds and installs work as for an iPhone, with the same yes first (rule
  7), naming the Apple TV. `--device <UDID>` names a paired one; else the
  default Apple TV (`default_tv_udid`), else the only one paired.
- Graft never registers a device, an Apple TV included: a registration takes
  one of the account's yearly device slots, which removing the device
  doesn't give back. `appletv-paired`'s `registered`, and a TV's `device`
  event's, say whether the developer account has it (null: no App Store
  Connect key, or it couldn't be read, or a free Apple ID before `xcode_tv`
  is saved, even with a key left in config.yaml). When it's not true, tell
  the person to add the TV at developer.apple.com under Devices › +, with
  the platform that includes tvOS and its UDID. Never offer to do it for
  them. (A free Apple ID is the one exception: its TV goes through Xcode,
  below.)
- `--forget-device <UDID>` removes this Mac's pairing with an Apple TV (ask
  first, rule 8). Its `device-forgotten` event's `note` says how to remove
  the Mac on the TV too; pass it on.
- Pairing failures exit with the device-error code and an
  `appletv-pair-failed` {kind, message}: `appletv-none-waiting` (the TV
  isn't showing its pairing screen), `appletv-several` (ask which, then
  `--name` with its name or `identifier`), `appletv-pin-refused`,
  `appletv-pairing-timed-out`, `appletv-pairing-canceled` (no PIN was
  typed), `appletv-unreachable`, `appletv-no-longer-trusted` (pair it
  again), `appletv-not-paired`, `appletv-unusable`, `appletv-udid-conflict`.
- Pairing a TV that was paired before keeps the earlier pairing record
  until `--forget-device`; `appletv-paired`'s `replaced` says so.

## Apple TV through the person's own Xcode (free Apple ID)

A free Apple ID installs on an Apple TV through the person's own Xcode, which
does the signing. Graft reads Xcode and never changes it.

- `--xcode-tv-status [--device <UDID>]` checks six setup rows and emits
  `xcode-tv-status` {ready, xcode, team_id, free_teams, rows, same_apple_id,
  team_saved} once. `xcode` is {path, version} or null; `rows` is `xcode`,
  `first-launch`, `apple-id`, `tv-in-graft`, `tv-in-xcode`, `tvos-supported`,
  in that order, each {key, ok, waiting, label, fix, action}. The rows can be
  done top to bottom: `tv-in-graft` comes before Xcode's pairing because Graft
  checks Xcode's pairing for that TV. `fix` is the sentence to give the
  person, null when the row is fine. `waiting` is true when the row isn't
  checked yet because a row above it can't pass: it still has its `fix`, and
  its `action` is null; the first row that isn't ok is never a waiting one.
  `action` is `get-xcode`, `open-xcode`, `choose-team`, `add-apple-tv` or
  null. `ready` is true when all six are ok. `team_saved` is true when config.yaml's
  `xcode_tv.team_id` is `team_id`: when Xcode has one free team, the status
  uses it without saving it, and builds need it saved. It only reads: it never
  opens Xcode, installs or signs.
- `--xcode-tv-team <TEAMID>` writes `xcode_tv.team_id` to config.yaml, after
  checking that Xcode lists it as a free team, and emits `xcode-tv-team`
  {team_id}. A paid team, an unknown team, or a paid config is refused with a
  plain message. Use it when `team_id` is null and `free_teams` has several:
  ask the person which Apple ID to use.
  When `ready` is true and `team_saved` false, run
  `--xcode-tv-team <team_id>` before an Add or a build. It only records the
  one free Apple ID Xcode already has, so it needs no question.
  After a switch to another free team, the next build or re-sign of an app
  installs a second copy of it on the TV, under the new team's ID. The old
  copy stops opening when its 7 days end, and the person can delete it.
- A build of a tvOS app on a free config with `xcode_tv` works as for a paid
  one, with the same yes first (rule 7), but its `sign` stage signs through
  the person's own Xcode: the pre-flight's rows are the TV's and the six
  above, and a failing one stops the build with that row's fix as
  `build-end`'s `error`. The stage builds a tiny Xcode project once per
  bundle ID (each a `log` line), which makes the week's App IDs: a free
  Apple ID gets 10 in any 7 days, and the app and each of its extensions is
  one, renamed `<bundle ID>.<TEAMID>`. The first build has Xcode register
  the TV to that Apple ID's team; nothing else in Graft registers a device.
  What the app asked for that a free Apple ID can't have (push
  notifications, iCloud and so on) is said once, as a warning.
- Before `xcode_tv` is saved, a tvOS app on a free config is refused, with
  a hint that names `--xcode-tv-status`. Its build fails (exit 1) with
  "Apple TV app '<name>' builds through Xcode once the Apple TV setup is
  done", and its `--check` row fails with the same words (exit 3). Add is
  refused (exit 2) with "An Apple TV app builds through Xcode once the Apple
  TV setup is done". Never offer `--delivery livecontainer` for a tvOS app:
  the CLI refuses it.
- When the extensions would need more App IDs than the week has left,
  `build-end` has `next_step: "extensions-over-limit"`. Ask the person
  whether to install without the extensions; if yes, build again with
  `--no-extensions` (`--update` takes it too, for the builds it runs). When
  the app's own ID doesn't fit, the error says the date one frees up: wait
  until then.
- On such a config, `registered` (on `appletv-paired` and a TV's `device`
  event) says whether the newest profile Xcode made for the team lists the
  TV: false until the first build. Don't send the person to
  developer.apple.com for it.
- An install the TV refuses because it has as many apps from a free Apple ID
  as it allows says so: the person removes one from the TV, then builds
  again.
- A free profile lasts 7 days, and Xcode makes a new one only after the old
  one has expired. Each install records when its profile ends, as
  `profile_expires` (ISO 8601 UTC, ending in `Z`) on the `delivery-state`
  event for `--device <UDID>`; it's absent for an app that wasn't signed
  through Xcode. Read it from there: never work it out as 7 days from now.
- `--resign-tv <app> [--device <UDID>]` signs the archive last installed on
  that TV again through Xcode, installs it and records the new expiry. It
  installs on the TV, so it needs a yes (rule 7). Before the old profile ends
  the expiry stays the same, because Xcode hands back the same profile; it
  still reinstalls, which closes the app if it's open. When the week's App IDs
  can't cover it, it fails with the date one frees up; it never offers
  `--no-extensions`. It first checks that the TV answers a short browse, or a
  short connection at the address it was last reached at: if neither does, nothing is signed or installed,
  `build-end` has `waiting: true` with "Couldn't reach <TV>. Make sure it's on and on the same network as
  this Mac." as `error`, and it exits 0. With `--if-installed`, the flag
  Graft.app's automatic re-sign uses, it then asks Xcode's device tool whether
  the TV still has the app, which only reads the TV. If the person deleted
  it there, nothing is signed or installed, `build-end` has `not_on_tv: true`
  with "<app> isn't on <TV> anymore, so Graft didn't put it back." as
  `error`, and it exits 0. If Xcode can't say, the warning "Couldn't ask
  Xcode which apps the Apple TV has, so Graft re-signs it anyway." comes
  first, and it re-signs as without the flag. Leave the flag off when the
  person asks for a re-sign: without it, `--resign-tv` installs the app
  whether or not the TV has it. If the profile that comes back has
  already ended, nothing is installed and it exits 7 with "Xcode didn't make
  a new profile yet. Graft tries again within the hour."
  A paid config, a non-tvOS app, and an app that wasn't signed through Xcode
  on that TV are refused with exit 2. It runs in a `build-start` /
  `build-end` envelope, like `--reinstall-build`. `--reinstall-build` and
  `--update` sign an expired archive again the same way instead of installing
  the old signing.

## Reading results

- Exit status 0 is success. Otherwise stderr ends with `error: <message>`,
  often followed by `hint: <what to do>`.
- A build exits 1 when any app failed, whatever the cause. Read each
  `build-end`: its `error` holds the message and the hint. An export
  (`--export-ipa`) exits with its failure's own code, and its `build-end`
  has `reason` too (step 5).
- `--update --plan` emits only `update-plan`. `--update` emits `update-plan`
  first and `update-end` {ok, stopped, updated, failed, blocked, not_started,
  waiting} last, with one `update-app-end` {app, ok, stopped, done, left,
  error, targets} between for each app it covers, and exits 1 when any app
  failed or was blocked. It covers each app in the plan that has something
  to do: an app with nothing to do gets no `update-app-end`. `--all` also
  leaves out an app whose `install_skipped_reason` is set, and one whose
  only work is on devices that are waiting. A device that's only waiting isn't a
  failure, nor is one unplugged during the run, before or during its
  install, which waits too: `update-end`'s `waiting` counts them. A Stop
  while it plans emits only `update-end`.
- `update-stopping` {app, step}: a Stop came during a push or an install
  (`step` `lc-push` or `install`) or a tweak's swap into the library
  (`tweaks`, `app` null). That step finishes, then the run stops. A second
  Stop cancels a push or an install.
- A target's `waiting` says its device isn't connected, and its
  `blocked_reason` why else it can't install now (no LiveContainer on it,
  Developer Mode off, or not in the profile that signs the app). A plan's
  `blocked_reason` is set only when no device with something to do can take
  it, and joins their reasons. `store.skipped_reason` says why the App Store
  step won't run (`held at …`, `needs Apple silicon`, `decryption isn't set
  up on this Mac`, `not signed in to the App Store`, `couldn't check the App
  Store`, or the Apple ID doesn't have that version). The two about setup are
  the person's (rules 3 and 4).
- `install_skipped_reason` is `not installed yet` for an app never delivered
  (build it instead), `Update was stopped on every device it's on` after
  `--drop-update-target` dropped them all, "Build & Install <app> once, so
  Graft knows which device it's on" for an app whose installs never
  recorded a device Graft can name, and `the delivery log can't be read`
  when Graft couldn't open its delivery records, so it knows no device.
  With `manual_install` true it's an install only offered on that device
  (`Re-installed an older build`, or the last install couldn't be found on
  the device): a build does it, on the person's yes, with `--device`.
- `update-app-end`'s `left` is the app's steps still to do, and each of its
  `targets` {udid, device_name, ok, error, left, waiting} says how that
  device went. A device a Stop kept from starting has `ok` false, `error`
  null and `left` ["install"]. One that isn't connected has `waiting` true,
  `ok` false, the waiting sentence as `error` and `left` ["install"], and
  isn't a failure. `graft --update <app>` again does what's left.
- `--update-tweak` refuses a tweak update that isn't verified (exit 2, with
  the reason, the source and its `confirm_key` in the hint) unless
  `--trust-tweak` gives that update's `confirm_key`; one that changed since
  that key was read exits 2 too. Its download is refused with exit 9, and
  nothing changes, when it isn't a .deb of that package at that version, or a
  different file has its name. `--trust-tweak` with a bare filename, or
  anything but a `confirm_key`, exits 2; one naming a file the library doesn't
  have exits 15.
- `--install-to-mac` emits `handed-to-playcover` once PlayCover has the IPA,
  then `playcover-installed` {bundle_id, version, settings_disabled,
  settings_restored} when PlayCover has installed it, or
  `playcover-install-unconfirmed` {waited_s} when the wait ran out first.
  Neither is a failure. When `settings_disabled` isn't empty, tell the
  person: Graft turned those PlayCover settings off on the app's first
  handoff, and keeps whatever they set in PlayCover after that.
- Listings end with a sentinel event (`devices-end`, `preflight-end`,
  `canister-search-end`, `appstore-search-end`, `staged-ipas-end` and the
  like), even when they found nothing. No sentinel means the output was cut
  off.
- Warnings are `log` events with `"source": "warning"`, and also go to stderr.
- Hints are written for the person and often name a button in Graft.app.
  Pass them on in plain words, and follow one yourself only when the rules
  above allow it.

| Exit | Meaning |
|---|---|
| 1 | A failure with no code of its own, or a build in which any app failed |
| 2 | A config problem (including "needs a paid Apple Developer Program membership"), or a usage error |
| 3 | A missing tool, certificate, profile or device; `--check` with a failing row |
| 4 | No staged IPA to build from |
| 5 | The IPA is malformed or failed its decryption check |
| 6, 7, 8 | cyan couldn't inject the tweaks; signing failed; installing on the device failed |
| 9, 12 | Canister, or a tweak download Graft refused (not a .deb of that package, or another file's name); an APT repository |
| 10, 11 | App Store Connect; a dump from a jailbroken device |
| 13 | An App Store lookup or search, or an App Store URL it couldn't read |
| 14 | A provided IPA didn't validate |
| 15, 16 | No such tweak in the library; the tweak is still attached to an app |
| 17 | The staged IPA is the last one an app can build from |
| 20 | App Store download or decryption (ipatool or UnfairPlay) |
| 21 | LiveContainer |
| 22 | Several devices are connected and none was named: ask the person which, then pass `--device` |
| 23 | Open with JIT (`--jit`, `--jit-prepare`, `--jit-remove-ddi`) |
| 64 | A build with no app named |
| 141 | Whatever read stdout stopped reading |
| 129, 130, 143 | Stopped by a hang-up, by Ctrl-C (`--update`, `--jit`), or by SIGTERM (the app's Stop) |

## Troubleshooting

- The README's [Troubleshooting](README.md#troubleshooting) table lists
  common error messages and their likely causes; so does
  <https://graftipa.com/wiki/troubleshooting/>. The wiki,
  <https://graftipa.com/wiki/>, also has the user guide and the CLI reference.
- `graft --check --json` checks the tools, the device and LiveContainer.
- `graft --builds --json` gives build ids; `graft --build-log <id>` prints
  that build's saved log.
- An iPhone or iPad that lists no apps is usually locked: ask the person to
  unlock it and stay on the home screen.
