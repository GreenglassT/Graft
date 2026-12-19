# CLI Reference

The `graft` commands, grouped by what they do.

Almost every command takes `--json` (see
[Scripting](cli-scripting.md#scripting)), and every one takes
`--config <path>`. `graft --help` lists every flag but `--describe` (see
[Scripting](cli-scripting.md#scripting)).

## Apps

```bash
graft --list                                       # apps: bundle id, pin, tweaks, delivery state, store (--json: account, mode)
graft --appstore-search "example"                  # iPhone apps that match, from this Mac's region's store
graft --appstore-search "example" --country GB --limit 10
graft --add-app https://apps.apple.com/app/id123456789 [--delivery livecontainer]
graft --add-app-manual --name example --bundle-id com.example.app --display-name Example --store-country GB
graft --add-app-manual --provide-ipa ~/Downloads/Example.ipa      # the app, from the IPA's own name and bundle id, then the IPA staged for it
graft --add-app-manual --name example --bundle-id com.example.tv --platform tvos   # an Apple TV app (Sideload)
graft --remove-app example                         # cached IPAs and build history are kept
```

- `--appstore-search` needs no Apple ID. It asks the public iTunes Search API
  and sends only the search term and a country code. Its table ends with the
  `--add-app-manual` line for the store it searched: pass `--store-country` as
  it shows, so the app's update checks ask the same store.
- `--country` takes the two-letter code of a country with an App Store. A
  territory or `UK` is accepted as the store it uses (GB), with a note; a code
  with no store is refused. Without it, Graft uses the store of this Mac's
  region, or the US store if it can't read one or the region has none.
- `--limit` defaults to 25 and stops at 50. `--json` adds each result's icon,
  cached for a week in `~/.cache/graft/appstore-search-icons/`.
- `--add-app-manual --provide-ipa` refuses a file it can't use, a
  `--bundle-id` that isn't the file's, and an encrypted file this Mac can't
  decrypt, before anything is added. A staging that still fails leaves the
  app added and says how to stage the IPA again. It is the one pair of verbs
  Graft runs together in one command: any other two are refused.

## App options

```bash
graft --set-app-options --app example --delivery livecontainer   # or sideload
graft --set-app-options --app example --store-country GB          # the store it's looked up in
graft --set-app-options --app example --lc-bundle-id com.kdt.LiveContainer2.ABCDE12345
graft --set-app-options --app example --no-lc-bundle-id           # drop the pin
graft --set-app-options --app example --auto-profile              # or --no-auto-profile
graft --set-app-options --app example --app-version 99.0          # "" keeps the app's own
graft --set-app-options --app example --info-plist '{"UIRequiresFullScreen": true}'   # '{}' clears
graft --set-app-options --app example --icon ~/Pictures/example.png   # "" removes it
```

`--set-app-options` also takes `--preferred-version`, `--display-name`,
`--[no-]keep-bundle-id`, `--[no-]strip-extensions`,
`--[no-]strip-supported-devices` and `--compression-level`.
`--auto-profile` on a LiveContainer app still saves it, with a warning that it
has no effect until the app is delivered by sideload.

For the advanced options (see
[Advanced options](building-and-delivery.md#advanced-options)),
`--set-app-options` also takes `--minimum-ios`, `--[no-]remove-watch-app`,
`--[no-]enable-documents`, `--[no-]thin`, `--[no-]export-fakesign` and
`--export-entitlements`, besides the three above. `--info-plist` and
`--export-entitlements` take a JSON object and replace the whole list.
`--describe`'s `app_option_targets` says which builds use each. One the app's
delivery doesn't use still saves, with a warning; the two export options, used
only by `--export-ipa`, save without one.

## App Store

```bash
graft --appstore-status                     # ipatool installed and signed in? UnfairPlay enrolled?
graft --appstore-login                      # asks for the Apple ID, the password, then the code if Apple asks
graft --appstore-logout
graft --appstore-check                      # App Store version vs. your staged IPA, per app
graft --appstore-get --app example          # download, decrypt and stage the latest version (nothing if <bundle id>_<version>.ipa is staged)
graft --appstore-versions --app example     # the versions the App Store has for your Apple ID, newest first, with their ids
graft --appstore-get --app example --version-id <id>   # get that version, and hold the app at it
graft --appstore-claim --app example        # Get (free): only for an app the App Store lists at 0
```

- `--appstore-status` prints the Terminal commands for whatever is missing,
  with the paths filled in.
- `--appstore-login` reads the Apple ID, the password and the code from stdin,
  and asks for each in a terminal (the password without echo). None of them is
  ever an argument.
- `--allow-unverified` with `--appstore-get` or `--provide-ipa` stages a decrypt
  UnfairPlay couldn't verify, with a warning.
- `--again` with `--appstore-get` downloads even when that version is already
  staged.
- A get downloads nothing when what it would get is staged already: for the
  latest, `<bundle id>_<version>.ipa`, as a get, `--provide-ipa` or `--decrypt`
  names it. A `--version-id` get stages `<bundle id>_<version>_<version id>.ipa`
  instead, which a plain get doesn't count, and counts the plain file only
  while no other build of that number has been listed.
- `--appstore-versions` reads the number and date of ten versions at a time,
  starting at `--offset` (`--limit` reads up to 50), and remembers them. The
  rest are listed by id.
- `--version-id` holds the app at the version it gets: `preferred_version` pins
  it, `preferred_build` names that build, and `--appstore-check` doesn't
  call a newer one an update. A plain `--appstore-get` lets go of the hold. See
  [Get an older version](app-store.md#get-an-older-version).

To set up decryption in Terminal, list the apps that can do it, save the
script, run it as root, then finish as yourself:

```bash
graft --appstore-enroll-candidates
graft --appstore-enroll-command --app "/Applications/<that app>.app" > enroll.sh
sudo /bin/sh enroll.sh
graft --appstore-enroll-finish <the folder it prints>
```

A `graft` that isn't Graft.app's own (a pipx install, or a Debug build), or an
ad hoc signed Graft.app, has nothing to check root's UnfairPlay against, so
`--appstore-enroll-command` refuses unless you pass `--allow-unverified-helper`.

## Other IPA sources

```bash
graft --provide-ipa ~/Downloads/Example.ipa --app example
graft --jailbreak-probe                     # whether the device looks jailbroken: an SSH banner read, no login
graft --decrypt-check                       # what, if anything, is blocking a dump right now
graft --decrypt com.example.app             # dump an installed app by bundle id
graft --decrypt-frontmost                   # dump whatever app is on screen
graft --decrypt com.example.app --decrypt-backend bagbak
graft --set-ssh-password                    # the device's root SSH password, into the Keychain
graft --usbmux-connect <UDID> 22            # ssh's ProxyCommand in the frida-server steps: stdin and stdout to that device port, over USB
graft --inspect-ipa ~/Downloads/Example.ipa  # what an IPA is and what adding it would do; changes nothing
graft --provide-ipa ~/Downloads/Example.ipa --app example --hold   # and hold the app at its version, so builds use it
graft --staged-ipas                         # every staged IPA, and anything stripped from it
graft --cached-ipa example                  # which IPA a build of "example" would use
graft example --save-ipa ~/Desktop/Example.ipa   # save that IPA, as it is
graft --delete-staged com.example.app_1.2.3.ipa
```

`--save-ipa` saves the IPA `--cached-ipa` names, a hold honored:
decrypted, not signed, no tweaks or app options, and no Apple ID account
data. If the staged IPA still holds that data, Graft takes it out of the
staged file first, as a build does; otherwise it's saved byte for byte.
It's for your own use. It changes nothing else in Graft. It takes one app,
refuses an IPA that's still encrypted (exit 5) or no staged IPA (exit 4),
warns when it can't tell whether the IPA is encrypted, and checks the path
as `--export-ipa` does, with its exit codes: it won't save into Graft's own
folders, and won't replace a file that's already there unless you add
`--overwrite`. It writes to a hidden temp file beside the path and moves it
into place, so a stopped or failed save leaves nothing behind. Under
`--json` it emits `ipa-saved` {app, path, version, bundle_id, size,
sha256}. `--dry-run` says which staged file it would save, and where.

`--decrypt-mode` accepts only `all`, the default: bagbak's other modes dump
bare binaries or extensions, which a build can't use. Pass
`--keep-encrypted-extensions` to fail a dump instead of dropping extensions it
couldn't decrypt.

## Tweaks and repos

```bash
graft --search "some tweak"                 # search canister.me
graft --fetch com.example.sometweak         # download a package by id (SHA-256 checked)
graft --fetch com.example.sometweak --fetch-repository <repository_id>   # from the repository a search listed (needed when several list it)
graft --fetch https://example.com/some-tweak.deb --fetch-sha <sha256>
graft --tweaks                              # list what is in tweaks_dir
graft --attach-tweak some-tweak.deb --app example
graft --detach-tweak some-tweak.deb --app example
graft --delete-tweak some-tweak.deb         # to the Trash; refused while an app uses it
graft --tweak-updates                       # newer published versions?
graft --update-tweak some-tweak.deb         # download the newest and re-point the apps using it
graft --update-tweak some-tweak.deb --trust-tweak <confirm_key>   # one Graft can't verify, from --tweak-updates --json
graft --add-repo https://repo.example.com
graft --repos
graft --repo-packages https://repo.example.com [--refresh]
graft --remove-repo https://repo.example.com
```

A `--fetch` by package id is checked against Canister's published hash, when
Canister has one. A URL is checked only if you pass `--fetch-sha`. Either way
Graft names the file (`<package id>_<version>.deb`), refuses one that isn't a
.deb (or, by package id, isn't that package), refuses to replace a different
tweak of that name, and records where it came from. A fetch by package id that
more than one Canister repository lists names them and stops (exit 2): pick one
with `--fetch-repository`.

A tweak's updates come only from where it came from. `--tweak-updates` says
whether each one is `verified`: that source is on record, uses HTTPS and lists
a checksum for the new version. `--update-tweak` refuses one that isn't (exit
2), with why, unless you pass `--trust-tweak` with its `confirm_key`, which
`--tweak-updates --json` gives. The key is for that update alone: if the source
offers something else by then, it's refused too.

## Building

```bash
graft example                       # build and deliver
graft example other                 # several apps in turn
graft example --dry-run             # show what would happen without doing it
graft example --skip-install        # build (and sign, for sideload) only
graft example --device <UDID>       # this build to that device (it must be connected)
graft example --for-playcover       # also make the build loadable on this Mac under PlayCover
graft --install-to-mac <filename>   # hand a staged IPA or an archived build to PlayCover
graft example --export-ipa ~/Desktop/Example.ipa   # inject the tweaks, save the IPA
graft example -v                    # verbose, and keep the temp directory
graft --update example              # newer tweaks, newer App Store version, then build once and install on each device it's on
graft --update --all --plan         # what an update of every app would change; changes nothing
graft --update example --with-affected   # also install the apps that share an updated tweak
graft --drop-update-target example --device <UDID>   # stop updating it on a device that's gone
```

`--export-ipa` never signs with your certificate and touches no device (see
[Exporting an IPA](building-and-delivery.md#exporting-an-ipa)). It takes one
app, refuses `--device`, `--skip-install` and `--for-playcover`, and won't
replace a file that's already there unless you add `--overwrite`. Under
`--json` its last event before `build-end` is `ipa-exported`, with the file's
`path`.

Before it builds, it checks where the file goes, and that it can write a file
in that folder. It writes the IPA to a hidden `.<name>.<random>.partial` file
beside the path, then moves it into place, so a failed or stopped export
leaves nothing behind. If graft is killed outright mid-write, that hidden file
can be left there: it's safe to delete. The file's permissions are a new
file's, as your umask sets them.

How an export ends, by its exit status and, under `--json`, `build-end`'s
`reason`. The reason is null when the export worked, was stopped, or failed
another way (cyan failing, say), which the exit status tells as it does for a
build.

| Exit | `reason` | Meaning |
|---|---|---|
| 0 | null | The IPA was written |
| 2 | `exists` | A file is already at the path. `--overwrite` replaces it |
| 2 | `bad-destination` | The path is a folder, its folder isn't there or is one of Graft's own, or it starts with `~name` for a user this Mac doesn't have |
| 1 | `unwritable` | graft can't write in that folder: its permissions, macOS's privacy controls, or a read-only disk |
| 1 | `no-space` | The disk is full |
| 1 | `write-failed` | Writing the file failed another way |
| 4 | `no-ipa` | No IPA is staged for the app |

`--skip-decrypt-check` skips the decryption check. A Stop (SIGTERM) ends the
build where it is: nothing is recorded as a failure, and under `--json` the
last event is
`{"type": "build-end", "ok": false, "stopped": true, "error": null, ...}`.

`--update` updates the app's tweaks that have a newer build (each one once,
for every app that uses it), gets the App Store's newer version (never buying
or claiming one, and never for an app held at a version), then, one app at a
time, builds once and installs on every device the app was installed on: the
build's own install on the first (the default device first, then by name),
and the same build on each of the others. It also installs a change staged
since a device's last install, on that device. A device that isn't connected
waits while the others install, a device that fails doesn't stop the others,
and an app never installed is left to a build. A tweak update Graft can't
verify is left out unless you confirm it with `--trust-tweak <confirm_key>`,
the key `--plan --json` gives it (once per tweak); if that update changed
since, the app isn't updated, and says so. `--plan` says what it would do,
device by device, and changes nothing; it reads no keychain. Run it again to
pick up where a failed or stopped update left off: it installs only where the
app isn't up to date. A Stop during an install, or while a tweak is being
swapped in, lets that finish first, and the devices after it aren't started;
a second Stop ends the install too. See
[Updating your apps](building-and-delivery.md#updating-your-apps).

`--drop-update-target APP --device UDID` stops updating an app on a device
it was installed on, for a device that's gone (sold, retired or reset), until
the app is installed there again. It changes nothing on any device.

## Build history and delivery state

```bash
graft --builds [--builds-app example] [--builds-limit 20]
graft --build-log 42                # the saved log of build 42 (builds run with --json, as the app does)
graft --reveal-build 42             # show its archived IPA in Finder
graft --reinstall-build 42          # deliver that archive again, without rebuilding (same delivery mode only)
graft --prune-builds --dry-run      # what retention would remove
graft --prune-builds [--keep 1]     # apply it now
graft --delivery-state [--app example]   # would building now produce something different?
graft --reconcile [--app example]        # check the device first, then report
```

`--dry-run` previews only a build, `--export-ipa`, `--save-ipa`, `--jit`,
`--prune-builds`, `--init --account` and `--remove-data --items`. Every other command refuses
it, before doing anything, rather than running for real under a flag that
said it wouldn't.

## LiveContainer

```bash
graft --lc-status                     # LiveContainers on each device, who manages them, upstream version
graft --lc-install                    # paid only: install or update all three (default device, or --device)
graft --lc-install --instances 1      # only the primary (comma list: 1,2,3)
graft --lc-install --channel stable   # stable instead of nightly (nightly is what upstream recommends)
graft --lc-install --force            # replace LiveContainers AltStore or SideStore manages
graft --lc-push-cert                  # paid only: put your .p12 in the primary's Documents
graft --lc-clean --cert-only          # remove the certificate once imported
graft --lc-clean                      # remove the certificate and the IPAs Graft pushed, wherever each went
```

`--lc-status` and `--lc-clean` work with either account. `--devices` names the
LiveContainer a push would use.

## Devices

```bash
graft --devices                     # connected devices over USB and Wi-Fi, and paired Apple TVs
graft --device-info [--device <UDID>]   # storage, battery, Developer Mode
graft --device-apps [--with-icons]  # user apps on the device
graft --pair-apple-tv [--name <name or identifier>]   # pair an Apple TV over Wi-Fi; type the PIN it shows
graft --forget-device <UDID>        # forget a paired Apple TV
```

- `--pair-apple-tv` needs the Apple TV showing Settings › Remotes and Devices ›
  Remote App and Devices. It reads the PIN as one line from the keyboard (or
  stdin), never as an argument. With several TVs waiting, it lists them and
  asks for `--name`.
- `--forget-device` removes this Mac's pairing with an Apple TV and what Graft
  remembers of it. To remove this Mac on the TV too, open Settings › Remotes
  and Devices › Remote App and Devices there. An iPhone's or iPad's pairing is
  macOS's, not Graft's.
- Graft never registers a device, with one exception: on a free Apple ID,
  the first Apple TV build has Xcode register the TV to that Apple ID's
  team; nothing else in Graft registers a device. With an App Store Connect
  key, `--pair-apple-tv` reads your registered devices and says when your
  account doesn't have the TV, with its UDID and where to add it at
  developer.apple.com.

## Apple TV through your own Xcode (free Apple ID)

```bash
graft --xcode-tv-status [--device <UDID>]   # what's left before Xcode can sign for the Apple TV; only reads
graft --xcode-tv-team ABCDE12345            # which of Xcode's free Apple IDs Apple TV builds use
graft example --no-extensions               # install an Apple TV app without its extensions
graft --resign-tv example [--device <UDID>] # sign it again through Xcode and install it, for another 7 days
```

- `--xcode-tv-status` lists the six steps of
  [the checklist](apple-tv.md#the-checklist), each done or with what to do.
  With every step done and the free team not saved yet, it names the team
  and says "Save it with `graft --xcode-tv-team <team ID>`.": builds need it
  saved. It reads Xcode and the TV's pairing, and never opens Xcode,
  installs or signs.
- `--xcode-tv-team` takes one of the free teams the status lists. It refuses
  a paid team, a team Xcode doesn't list, and a paid account.
- `--no-extensions` is for when the app's extensions would need more of the
  week's 10 App IDs than are left. `--update` takes it too, for the builds it
  runs.
- `--resign-tv` signs the build installed on that TV again through Xcode
  and installs it. Before the profile ends, the date stays the same, because
  Xcode hands back the same profile. It first checks that the TV answers:
  if it doesn't, nothing is signed or installed, and it exits 0. If Xcode
  hasn't made a new profile yet, nothing is installed, and it exits 7. See
  [Day 7](apple-tv.md#day-7). `--reinstall-build` and `--update` sign an
  app whose profile has ended again the same way.
- `--if-installed`, with `--resign-tv`: re-sign only if the Apple TV still
  has the app (asks Xcode). The automatic re-sign uses it. If the TV doesn't
  have the app, nothing is signed or installed, and it exits 0.

## Open with JIT

```bash
graft --jit-check [--app example]   # is the device, and the app on it, ready? Changes nothing on the device
graft --jit --app example           # open the app with JIT over the USB cable (closes it first if it's open)
graft --jit --bundle-id com.example.app     # an app Graft didn't build, by its bundle id
graft --jit --livecontainer         # the app LiveContainer starts next in multitask mode
graft --jit --livecontainer --lc-bundle-id com.kdt.livecontainer.ABCDE12345   # in that LiveContainer
graft --jit --app example --jit-protocol wait   # auto (the default), attach (let go at once) or wait (answer its requests)
graft --jit --app example --jit-wait 600        # let go after 600 seconds if it hasn't finished (no limit by default)
graft --jit --app example --dry-run # what it would do: which app and process, the disk image, the mode
graft --jit-prepare                 # set up Apple's developer disk image ahead
graft --jit-remove-ddi              # remove the disk image Graft set up (iOS 27, which keeps it until it's removed)
```

Each takes `--device <UDID>`. All but `--jit-check` need the device connected
with a USB cable; `--jit-check` says when it isn't. A device on the cable that
Graft can't read, because it's locked or doesn't trust this Mac, is told what
to do, such as "Unlock it, then try again.", never to plug it in.

`--jit-check` changes nothing on the device: it opens no tunnel, sets up no
disk image, and never asks the device to trust this Mac. On this Mac it keeps
what it found in the app's code (a scan cache in `~/.cache/graft`), and
forgets Graft's record of a disk image the device no longer has. Graft.app
runs it each time you select an app, when the device on the app's build card
changes or moves between the cable and Wi-Fi, when a build ends, when Open
with JIT ends, and each time you open a device's page while you have apps;
never on a device while an app is open with JIT on it. `--jit --dry-run`
reads the device as `--jit-check` does, so it never asks the device to trust
this Mac either, and changes nothing on it.

`--jit`, `--jit-prepare` and `--jit-remove-ddi` take one lock per device
before they reach it: a second one on the same device stops at once, before
any Trust prompt. `--jit` and `--jit-prepare` may set up Apple's developer
disk image, which stays on the device until it restarts (on iOS 27, until
it's removed). `--jit-remove-ddi` removes only one Graft set up itself. On
iOS 27, Graft knows its own by its record of setting it up on that device
and the version the device reports for it: with no record, or another
version, Graft can't tell, and doesn't remove it. `--jit-check` says when
Graft set it up (`ddi_set_up_at`). A `--jit` on a device that needs apps
to ask for JIT runs until the app lets go, until Ctrl-C, which lets go of
it, or for `--jit-wait`'s seconds, a number above 0. `--bundle-id` refuses an
app that's part of iOS (`com.apple.*`). [Open Apps with JIT](jit.md) says which
devices need apps to ask, and what Graft.app shows.

A failed `--jit`, `--jit-prepare` or `--jit-remove-ddi` exits 23. Developer
Mode off exits 3, a LiveContainer problem 21, several devices connected with
none named 22, and a refused option, such as `--bundle-id com.apple.…` or a
paired Apple TV as `--device`, 2.

## Settings and account

```bash
graft --settings                    # the global settings
graft --set-settings --default-device <UDID>      # '' to unset
graft --set-settings --archive-keep 3
graft --set-settings --signing-cert <file> --signing-profile <file> --signing-team-id ABCDE12345
graft --set-settings --signing-tvos-profile <file>   # the tvOS profile Apple TV apps sign with ('' to unset)
graft --set-settings --default-tv <UDID>             # the Apple TV a tvOS app's build goes to ('' to unset)
graft --set-p12-password
graft --set-portal --asc-key-id ABCDE12345 \
  --asc-issuer-id 00000000-0000-0000-0000-000000000000 \
  --asc-key-file ~/Downloads/AuthKey_ABCDE12345.p8
graft --setup-portal                # the same key, with questions
graft --clear-portal                # remove it (the .p8 stays)
graft --check-update                # is a newer Graft out? (asks GitHub; downloads nothing)
graft --download-update             # download it into Graft's cache and check it (installs nothing)
graft --remove-data                 # what Graft keeps outside Graft.app, with sizes
graft --remove-data --items all     # remove it (see Removing Graft); add --dry-run to preview
```

Graft.app installs a download it checked with `--install-update`, which it
runs as it quits; see [Updating Graft](updating.md).
[Removing Graft](removing.md#what-it-removes) lists every item `--items` takes.

`--set-settings --signing-*` refuses on a free config rather than write part of
a `signing:` section, which would leave a config that no longer loads. To
switch account in Terminal, run `graft --init` again: on a free config it
offers to add a paid account, and on a paid one to switch to a free Apple ID,
keeping apps, repos and settings either way.
