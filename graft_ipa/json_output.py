"""JSON-Lines event emitter used by the GUI subprocess contract.

When the CLI is invoked with --json, all user-facing output is replaced by a
stream of newline-delimited JSON objects on stdout. Each object has a "type"
field plus event-specific keys.
"""

from __future__ import annotations

import json
import sys
from typing import Any, TextIO

# Every event type the CLI may put on the wire. This is half of the contract
# the GUI decodes against (`BuildEvent.decode` in Swift); the other half is
# CLIContract.eventsHandled, which a Swift test checks is a subset of this set
# via `--describe`.
#
# The registry is kept honest by `emit()` raising on anything unregistered:
# a new or renamed event blows up the first time any test exercises it,
# instead of being silently dropped by Swift's `try?` line decoding.
EVENT_TYPES: frozenset[str] = frozenset(
    {
        # `--list`'s first line, exactly once: `account`, `"free"` or
        # `"paid"`. Its own event because `--list` on a config with no apps
        # emits no `app` to carry the field, and that is every fresh install.
        "account",
        # One configured app, from `--list`: its config fields, plus
        # `account` — `"free"` (no `signing:` section: a free Apple ID,
        # LiveContainer delivery only) or `"paid"`. Config-wide, repeated on
        # every app because this is the event the GUI reads at launch. And
        # `needs_developer_mode`: true when the app is signed with a
        # development profile, null when its profile can't be read. And
        # the nine advanced options (`app_options.FIELDS`), each always present.
        "app",
        "app-added",
        "app-removed",
        "app-updated",
        # --- App Store acquisition (`appstore.py`) ---
        #
        # What the App Store path needs and has, from `--appstore-status`,
        # exactly once: `ipatool` {path, source, present, version, signed_in,
        # warning, install} and `unfairplay` {path, source, present, version,
        # enrolled, model_dir, install}, plus `setup_commands` — the Terminal
        # commands for whatever is missing (the app shows them only for a
        # missing tool: it has buttons to sign in and enroll). `install` is the one command
        # that installs that tool (a string, for a Copy button), or null when
        # it needs none or none can work here (UnfairPlay on an Intel Mac).
        # `ipatool.email` is the signed-in Apple ID's email (the Settings pane
        # shows it), or null; the account's name is never on the wire.
        # `ipatool.legacy_signin` is true for a sign-in another ipatool made,
        # which Graft's own can't read (`appstore_account.legacy_signin`);
        # `ipatool.unknown_reason` says why a `signed_in` of null that isn't
        # one is null: "no-verdict" (`auth info` gave none),
        # "keychain-no-answer" (`security` couldn't say, and ipatool wasn't
        # asked), "keychain-locked" (the login keychain is locked, so
        # neither `security` nor ipatool was asked) or
        # "graft-ipatool-signin" (the ipatool is any but Graft.app's own,
        # and the sign-in is Graft.app's own ipatool's, which this one can't
        # read without Keychain dialogs, so it wasn't asked;
        # `appstore_account.graft_signin`), else null;
        # `ipatool.unknown_message` is the CLI's own sentence for that reason,
        # with what to do (`ipatool.UNKNOWN_MESSAGES`), for the app's account
        # row, or null when `unknown_reason` is;
        # `unfairplay.model_problem` says why a model that exists can't be
        # used (not this user's, not readable), or is null; and
        # `ipatool.note` and `unfairplay.note` say why the tool config.yaml
        # names isn't the one that runs, with what to do, or are null: a
        # configured path that isn't there any more, so Graft.app's own copy
        # runs (`appstore.missing_path_note`), or for ipatool the 1.x default
        # spelled out (`appstore.ipatool_setting_note`, which goes into
        # `warning` instead when there is one). Each is also sent as a `log`
        # warning before this event, and printed in Terminal.
        "appstore-status",
        # One app's App Store version against what is cached: `app`,
        # `bundle_id`, `store_version`, `cached_version`, `update_available`,
        # `held_version`, `held_version_id`, `held_build`, `error`. One per
        # app, always — a lookup that failed is this event with
        # `store_version: null` and the reason in `error`, never silence, so
        # the GUI can tell "not asked" from "couldn't tell". `held_version` is
        # the version the app is held at (its `preferred_version` pin), or
        # null; a held app's `update_available` is always false
        # (`appstore.held_version`). `held_version_id` is the build held, when
        # a get by id set the hold (`preferred_build`), else null; and
        # `held_build` {number, count} says which of that version's builds it
        # is, from the oldest, when the App Store has more than one, else null
        # (`appstore.held_build`). `setup_missing`: why no get can run on this
        # Mac yet ("decryption isn't set up on this Mac", "not signed in to
        # the App Store"), from files alone, or null (`appstore.setup_missing`).
        # `not_in_store`: true when the store answered with no app for the
        # bundle id (`itunes.NotInStore`), which the app says as "Not on the
        # App Store" rather than as a check that failed; `error` still says it.
        "appstore-version",
        # `--appstore-versions`, one per version the App Store serves this
        # Apple ID for the app, newest first: `app`, `bundle_id`,
        # `external_id` (the id `--appstore-get --version-id` takes), `index`
        # (0 is the newest), `newest`, `version` and `release_date` (RFC 3339)
        # once read, else null, `staged` (that build's IPA is in the cache
        # under the name a get by id gives it, or the version's plain file is
        # while no other row read so far has the same version: a twin not yet
        # read isn't counted) and `error` (why
        # Apple wouldn't describe this version, or null). Only `--limit` versions from
        # `--offset` on are read; what was read before is remembered, so other
        # rows may have theirs too.
        "appstore-release",
        # `--appstore-versions`' sentinel, after the last `appstore-release`,
        # even when there are none: `app`, `bundle_id`, `count`, `offset`,
        # `limit`, `held_version` and `held_version_id` (as on
        # `appstore-version`).
        "appstore-releases-end",
        # A get changed the app's hold, after it staged (or found staged)
        # what it was asked for: `app`, `bundle_id`, `version` (the version
        # it is now held at, or null when a get of the latest let go),
        # `version_id` (the build held, its App Store version id, when the get
        # staged that build's own file, else null) and `previous` (the
        # version before, or null). Only when it changed. The
        # hold is the app's `preferred_version` (and `preferred_build`), so
        # the GUI reads the app list again. When the hold was changed while
        # the get ran (Edit App, another get), the get leaves it and warns
        # (`log`) instead. Also sent by `--provide-ipa` (a drop) and
        # `--decrypt` that stage the version an app is held at by build: the
        # plain file they stage may be another build, so the hold becomes one
        # by version (`version` and `previous` that version, `version_id`
        # null), with a warning (`appstore.let_go_of_the_build`).
        "appstore-hold",
        # `--appstore-get` (and an encrypted `--provide-ipa`) moving on to
        # `stage`: "download", "decrypt" or "stage". Its own event rather than
        # a `stage` name: STAGE_NAMES is the *build's* vocabulary and is held
        # equal to what a build emits.
        "appstore-stage",
        # What UnfairPlay reported: `app`, `encrypted_images`,
        # `decrypted_pages`, `plaintext_verified`. Emitted only for a decrypt
        # that was accepted — verified, or `--allow-unverified`.
        "appstore-decrypted",
        # `--appstore-get` stopped before downloading, because the App Store's
        # current version is already staged as a get stages it,
        # `<bundle id>_<version>.ipa` (`appstore.already_staged`), or, with
        # `--version-id`, that build is: its own file, or the plain one while
        # no other build of its number has been listed
        # (`appstore.already_staged_version`). `app`, `bundle_id`, `version`,
        # `filename` and `path` of that staged IPA. A get that exits 0 with no
        # `appstore-stage` and no `ipa-provided`: nothing downloaded or staged.
        # A `--version-id` get still holds the app at it, so `appstore-hold`
        # may follow. `--again` downloads anyway. A lookup that failed or named
        # no version never ends a get here: it downloads.
        "appstore-already-staged",
        # A get or an encrypted drop the CLI refused to stage, and why, as
        # data (C-UNVERIFIED): `app` and `reason`. Emitted just before the
        # refusal is raised, so the exit status and stderr are what they
        # always were. Reasons:
        # - `"unverified"` (UnfairPlay decrypted it but `PlaintextVerified`
        #   was false), which the GUI answers with "Use it anyway…" and a
        #   re-run under `--allow-unverified`;
        # - `"needs-license"` (the Apple ID doesn't own it) and `"paid"`
        #   (`--appstore-claim` on an app that isn't free), both carrying
        #   `price`, `formatted_price` and `track_id` from the iTunes lookup
        #   (null when it failed), which the GUI answers with Get (free) or
        #   Open in App Store;
        # - `"unverified-helper"` (`--appstore-enroll-command` without
        #   `--allow-unverified-helper`, when root couldn't check the
        #   UnfairPlay it runs), carrying `kind` ("ad-hoc": Graft.app's
        #   signature names no team; "not-bundled": this CLI isn't Graft.app's
        #   own), `helper` (the UnfairPlay root would copy and run) and
        #   `message` (why, as a sentence), which the GUI answers with a
        #   confirmation and a re-run with the flag.
        # Other App Store failures emit nothing here: the app has nothing to
        # offer for them beyond the message. A failed read of Graft.app's own
        # team is one of those: an error, never an unverified script.
        "appstore-refused",
        # --- App Store account, in the app (sub-project 4) ---
        #
        # `--appstore-login`, one event per step. `state` is "preparing"
        # (ipatool said the first sign-in can take minutes), "waiting"
        # (`elapsed`, whole seconds, while ipatool is silent), "needs-code"
        # (send the 2FA code on stdin now), "verifying", "signed-in" (`email`)
        # or "failed" (`reason`, one of appstore_login.REASON_*, `message`, a
        # plain sentence, and `hint`, what to do next as a string, or null
        # when there is nothing to add: "keychain-clear" says to unlock the
        # login keychain, "bad-version" where a good ipatool goes;
        # "unknown-prompt" when ipatool asked
        # something none of 2.8.0's prompts, "ipatool-changed" when
        # `--expect-ipatool PATH` named another ipatool, before stdin is
        # read). Never the password or the code: the
        # CLI holds them only in wipeable buffers and puts them nowhere but
        # ipatool's prompt.
        "appstore-login",
        # `--appstore-logout` finished: `signed_out` (always true when emitted).
        "appstore-logout",
        # One installed app UnfairPlay's `setup --app` can enroll this Mac
        # with: `path`, `name`, `bundle_id`, `opened` (it has been launched
        # once, which UnfairPlay's README asks for).
        "appstore-enroll-candidate",
        # The candidate listing's sentinel: `count`. Zero is an answer ("install
        # a free iPhone app from the Mac App Store first"), not silence.
        "appstore-enroll-candidates-end",
        # `--appstore-enroll-command`: `app` (resolved), `model_dir` (the
        # user's own model folder, which the root script never names),
        # `script` (the `/bin/sh` script the app runs as root behind the macOS
        # administrator prompt; its stdout is the work folder root made),
        # `helper` (the UnfairPlay it copies and runs), `verified` (whether
        # that script checks its copy against Graft.app's team signature),
        # and, when it doesn't, `unverified_kind` and `unverified_reason`
        # (as `appstore-refused`'s `kind` and `message`; null when verified),
        # `cancel_file` (a path that doesn't exist yet: the app creates it,
        # O_CREAT|O_EXCL 0600, to stop the run before or during it, and
        # removes it afterward; the script exits 67) and
        # `time_limit_seconds` (root's whole run is stopped after that long;
        # exit 68; 900, or more for an app over 6 GB). An unverified script is emitted only under
        # `--allow-unverified-helper`. The CLI is the only place that builds
        # it (`enrollment.root_script`).
        "appstore-enroll-command",
        # `--appstore-enroll-finish DIR` moved the model root's UnfairPlay made
        # in DIR into the user's model folder, as the user: `model_dir`,
        # `count` (files moved).
        "appstore-enrolled",
        # `--appstore-claim` got the free license: `app`, `bundle_id`,
        # `already_owned`.
        "appstore-claimed",
        # --- App Store search (`appstore_search.py`, `--appstore-search`) ---
        #
        # One app the iTunes Search API found, in the store's order. Fields:
        # - `track_id`, `bundle_id`, `name`, `developer`, `version`;
        # - `price`: a number, 0 for free, or null when the listing gives none;
        # - `formatted_price`: the store's own spelling ("Free", "$4.99"), or null;
        # - `currency`;
        # - `artwork_url`: the listing's largest icon, or null;
        # - `icon_path`: a small copy of the icon that the CLI downloaded and
        #   cached for the app to draw, since the app makes no connections of
        #   its own. Null when the listing has none or it couldn't be fetched;
        # - `configured_as`: the config.yaml app already using this bundle id,
        #   or null.
        "appstore-search-result",
        # The sentinel, last on success: `term`, `country` (the store asked,
        # upper-case), `count`, and `note`: how the store was chosen when
        # there is something to say (a region with no store: "Searching the
        # US store: your region has no App Store."), else null. A search that
        # found nothing is this event alone, so "no results" never reads as
        # "the search never ran".
        "appstore-search-end",
        # A search that got no usable answer, emitted just before the non-zero
        # exit (13, ITunesError; 2 for "invalid-term"), so the status and
        # stderr are what they always are. `term`, `note` (as on the
        # sentinel) and `reason`:
        # - "offline": itunes.apple.com couldn't be reached;
        # - "rate-limited": Apple answered 403, 429 or 503, its per-IP limit;
        # - "http": it answered with another error status;
        # - "malformed": it answered with something that isn't a result list;
        # - "invalid-term": the term isn't text (invalid UTF-8), so nothing
        #   was asked.
        # The app shows its own state for the first two
        # (`CLIContract.AppStoreSearchFailure`).
        "appstore-search-failed",
        # One app's resolved icon artwork: bundle_id, path (a string), source
        # (one of "ipa" / "app-store" / "device", or "unknown" for a cached
        # sidecar this project didn't stamp itself — see
        # `artwork.SOURCE_UNKNOWN`), and whether it was served from the
        # on-disk cache rather than freshly resolved. Emitted once per app
        # that resolves, from `--artwork`. Absent for an app every rung
        # missed on — that is an ordinary outcome (the GUI's letter-tile
        # fallback is correct for it), not an error, so nothing goes on the
        # wire and the human-readable path is the only place a miss is
        # explained.
        "artwork",
        # `app`, `ok`, `stopped`, `elapsed_seconds`, and `error` when it
        # failed. Under `graft --update`, one whose device went away during
        # the build or its install also has `waiting: true`, with the waiting
        # sentence as `error` (`update_run.Built.waits`): the device waits,
        # as the update's own events say. So does `--resign-tv`'s when its
        # Apple TV didn't answer, before anything was signed: it exits 0
        # (`cli._TVNotAnswering`). `--resign-tv --if-installed`'s, when the
        # Apple TV doesn't have the app anymore (the person deleted it), has
        # `not_on_tv: true` instead, with its sentence as `error`: nothing was
        # signed or installed, and it exits 0 (`cli._NotOnTheTV`). A failure
        # that is a step only the person can take also has `next_step`
        # (`GraftError.next_step`):
        # "developer-mode" for Developer Mode off on the device it installs
        # on, whose `error` holds the steps, and "extensions-over-limit" for
        # an Apple TV app signed through the person's own Xcode whose
        # extensions need more of the week's App IDs than are left
        # (`xcode_tv.build.ExtensionsOverLimit`: `--no-extensions` installs
        # it without them). An `--export-ipa`'s also carries
        # `reason`: null, or why the
        # export failed, one of `cli.EXPORT_FAILURE_REASONS` ("exists",
        # "bad-destination", "unwritable", "no-space", "write-failed",
        # "no-ipa"), for an agent that must ask before `--overwrite`.
        "build-end",
        "build-pruned",
        "build-record",
        # `app`, `bundle_id` and `delivery`, the app's delivery mode. An
        # `--export-ipa` delivers nothing, so its `delivery` is null and it
        # also carries `export_to`, the path it will write.
        "build-start",
        # `--cached-ipa`: `app` and `exists`; when it exists, the file a build
        # would use: `bundle_id`, `version`, `filename`, `path`, `size_bytes`,
        # and `save_ipa` (true: `--save-ipa` saves that file). Graft.app
        # offers Save IPA… only when `save_ipa` is there.
        "cached-ipa",
        "canister-fetch-end",
        "canister-fetch-start",
        "canister-result",
        "canister-search-end",
        "cli-contract",
        # --- What Graft keeps outside Graft.app (`remove_data`) ---
        #
        # `--remove-data`'s listing: one `data-item` per place, in order,
        # every one whether anything is there or not:
        # - `id` (what `--items` takes), `group` and `group_title` (the
        #   heading it is listed under), `title`, `detail` (what it is, in a
        #   sentence or two), `note` (a caution, such as another program
        #   sharing it) and `how` (how to remove it by hand, for one this
        #   command doesn't remove), each null when there is none;
        # - `paths` (strings) and `keychain` ([{service, account}]): where it
        #   is. Never a secret;
        # - `size_bytes`: the files' total, or null (keychain items, or not
        #   checked); `present`: true, false, or null when the keychain was
        #   locked or didn't answer, so it couldn't be checked;
        # - `default`: chosen unless unchecked, and what `--items all` takes
        #   (false for the passwords); `removable`: false for what the user
        #   chose (group "kept") and for Graft.app's own settings
        #   (`app-settings`), which the app removes itself.
        "data-item",
        # The listing's sentinel: `count`, `total_bytes` (of the removable
        # items that are there) and `keychain`: "checked", "locked" or
        # "no-answer" (then nothing more was asked of it).
        "data-items-end",
        # `--remove-data --items ...`: one per item named, after it was
        # removed (or, under --dry-run, would be): `id`, `ok`, `dry_run`,
        # `removed` (each path, and each keychain item as "<service>
        # <account>", that went), `failed` ([{what, reason}] for each still
        # there) and `freed_bytes`.
        "data-removed",
        # The removal's sentinel: `ok`, `dry_run`, `removed` and `failed`
        # (item ids) and `freed_bytes`. Exit 1 when any failed.
        "data-removal-end",
        "delivery-state",
        # `--reconcile` (Check device) asked a device about an app's last
        # delivery and it answered: `app`, `udid`, `device_name` (what Graft
        # last knew it as, `devices_seen`, else null) and `found` (whether
        # the delivered file is in its LiveContainer's Documents). Before
        # that app's `delivery-state`. None when no device was asked (not
        # connected, a sideload, a delivery that recorded none): a `log`
        # warning says why, when there's anything to say.
        "reconcile-checked",
        "device",
        # One connected device, from `--devices` (never `--brief`): `udid`,
        # `name`, `model`, `ios_version`, `connection_type`,
        # `livecontainer_bundle_id`, `livecontainer_known` (false when the
        # app listing failed or was empty, as a locked phone's is: then a
        # null bundle id says nothing), and `is_default` — whether this device's
        # `udid` matches the config's `default_device_udid`, whatever the case
        # (`Config.is_default_device`). At most one
        # `device` event per `--devices` call carries `is_default: true`;
        # zero do when the config names no default, or names one that is not
        # among the devices on the wire (a phone that is simply unplugged).
        #
        # `is_default` exists so the GUI can mark the configured build target
        # without a second subprocess: it used to spawn a whole extra
        # `--settings` invocation at launch just to learn this, then thread
        # the answer down through three views to reach the chip that shows
        # it. `cli._do_devices` already loads `cfg` to build this event and
        # was otherwise never reading it.
        #
        # One device as usbmux alone can describe it: `udid` and
        # `connection_type`, and deliberately nothing else. Emitted only by
        # `--devices --brief`, which never opens a lockdown session and so has
        # no name, model, iOS version, or `is_default` to report — `--brief`
        # answers only "which UDIDs are on the bus", and knowing the default
        # requires nothing more than the config already in hand, but adding
        # the field here would still be a field nothing reads on a path whose
        # whole point is being cheap.
        #
        # A separate type from `device` rather than a two-field version of it.
        # The GUI's `DeviceRecord` makes `name`, `model`, `ios_version` and
        # `connection_type` non-optional, so this payload under the `device`
        # name decoded to nil and was dropped by `try?`. The one-name
        # alternative — discriminate on whether `name` is present — would make
        # "a brief event" and "a full event that lost its name" the same
        # signal, turning a visible drop into a silent misclassification. And
        # no invocation emits both shapes, so nothing ever wants to decode "a
        # device event, either kind". See `cli._do_devices_brief`.
        #
        # `devices-end` is shared between the two paths on purpose: it has the
        # same shape and the same meaning on both, so one name costs nothing
        # there. The rule is about shape, not about which verb emitted it.
        "device-brief",
        # A device usbmux listed that couldn't be described (locked, or not
        # trusted yet): `udid` (what usbmux listed it by: its UDID, or for a
        # Wi-Fi device its network service name, `<Wi-Fi MAC>@<IPv6
        # address>`), `error`, and `seen_as`: the UDID of the device Graft
        # remembers with that name's Wi-Fi MAC, null for a UDID or no match.
        "device-error",
        # --- Apple TV (2.6, `appletv.flow`) ---
        #
        # `--pair-apple-tv`: one `appletv-found` {name, identifier} per TV
        # showing its pairing screen; `appletv-pin` {name} when the TV shows
        # its PIN, which the CLI then reads as one line on stdin (never an
        # argument, never in an event); `appletv-paired` {udid, replaced},
        # then the TV's `device` event. `replaced` is true when it replaced
        # an earlier pairing with the same TV, which a `log` line also says. A failure is `appletv-pair-failed` {kind,
        # message} before the device-error exit (`errors.AppleTVError`).
        "appletv-found",
        "appletv-pin",
        "appletv-paired",
        "appletv-pair-failed",
        # `--forget-device`: {udid, note}, the note saying how to remove this
        # Mac on the TV too.
        "device-forgotten",
        # `--xcode-tv-status`, exactly once: `ready` (all six rows ok), `xcode`
        # {path, version} or null, `team_id` (the free team in use, or null),
        # `free_teams`, `rows` [{key, ok, waiting, label, fix, action}] in
        # order (`waiting`: not checked yet because a row above it can't
        # pass; it still has its `fix`, and no `action`),
        # `same_apple_id` (true when `team_id` is the team behind a LiveContainer),
        # and `team_saved` (true when config.yaml's `xcode_tv.team_id` is
        # `team_id`: builds need it saved, and Xcode's one free team stands in
        # unsaved, so `--xcode-tv-team` saves it while this is false).
        "xcode-tv-status",
        # `--xcode-tv-team`, once config.yaml names the team: `team_id`, the
        # free team Apple TV builds through Xcode use.
        "xcode-tv-team",
        # A device Graft has seen before that this `--devices` didn't
        # describe (unplugged, or connected and locked), from
        # `devices-seen.json`: `udid`, `name`, `model`, `ios_version` (each
        # null when never said) and `is_default`. The configured default is
        # always one when it's set and not described, so the app names it
        # ("iPhone 15 Pro (not connected)") rather than showing its UDID.
        "device-seen",
        "device-app",
        "device-apps-end",
        # One device's storage and battery, plus `reachable`. Emitted exactly
        # once per `--device-info`, always — an unreachable phone is
        # `reachable: false` with four null stats, not silence.
        #
        # It used to be silence, and silence is indistinguishable from a
        # crashed CLI, a killed process, or a future bug that skips the emit.
        # Every other listing verb here has a sentinel (`devices-end`,
        # `device-apps-end`, `preflight-end`, `repos-end`); this one had none.
        # `read_device_info` really does distinguish "no phone" (None) from
        # "the phone declined a domain" (a record of nulls), and that
        # distinction is worth keeping in the library — but at the CLI boundary
        # it evaporated, because all-nulls and no-event render identically.
        #
        # The flag is what lets a store say "don't overwrite last-known-good":
        # a phone that misses one lockdown handshake must not blank a strip
        # that read 81% a moment ago. Nothing polls this verb — the GUI runs it
        # when a pane is pointed at a phone and when Refresh is pressed — so
        # the case it protects is a *press* landing on a blip, which is the
        # worst moment for the strip to empty: the gesture was meant to confirm
        # the reading. See `DeviceInfoStore`, which does the merging.
        #
        # Individual fields are null when the phone declined that domain, which
        # a locked phone routinely does — a separate condition from `reachable`.
        # `developer_mode` is true or false on iOS 16 and later and null
        # before, or when it couldn't be read; null never blocks a build.
        "device-info",
        "decrypt-start",
        "decrypt-end",
        # A dump that failed (`--decrypt`, or `--decrypt-frontmost` once it
        # has read the app on screen), once, before the error and hint go to
        # stderr: `bundle_id`; `error` and `hint`, as stderr says them, in
        # the app's words; `failure`, the key of the rule in
        # `dump.diagnose.RULES` that explained it, or null; and `retry`, what
        # a second run of the same dump can fix, as a stable word
        # (`dump.base.RETRIES`: "strip-extensions"), or null for nothing,
        # always sent. The app offers its retry on `retry` alone, never on
        # the hint's wording (`DeviceAppsStore.canRetryDroppingExtensions`).
        "decrypt-failed",
        # Whether a dump could run right now, and what is blocking it. Read-only
        # and quick, so a pane can ask before offering the action rather than
        # after spending thirty seconds failing.
        "decrypt-check",
        # `--jailbreak-probe`: whether an SSH server answers on the device
        # (`device`, `ssh_banner`, `jailbroken`, `checked_at`), read only with
        # no login, so the app can ask on connect.
        "jailbreak-probe",
        # --- Open with JIT (`jit/command.py`, spec §4.1) ---
        #
        # `--jit-check`, once, always: whether the device (and an app on it)
        # is ready, read only; an unreachable device is `reachable: false`.
        "jit-check",
        # `--jit`: each step's start, end, skip or (the download's) progress.
        "jit-step",
        # `--jit`: attached to the app, or LiveContainer's LiveProcess.
        "jit-attached",
        # `--jit`: waiting for the app to ask (`for`: "request").
        "jit-waiting",
        # `--jit`: each request the app makes, and whether it was answered.
        "jit-request",
        # `--jit`: a region's pages as they're prepared, then once at the end.
        "jit-region",
        # `--jit`: a Stop or Ctrl-C came, and Graft is letting go.
        "jit-stopping",
        # `--jit`: exactly once, last (but after `--dry-run`, which emits only `jit-plan`).
        "jit-end",
        # `--jit-prepare`'s answer (CLI only).
        "jit-prepared",
        # `--jit-remove-ddi`'s answer.
        "jit-ddi-removed",
        # `--jit --dry-run`'s plan (CLI only).
        "jit-plan",
        "devices-end",
        # Binaries that are still encrypted after stage 2.5. A warning, not a
        # failed build — the pipeline carries on, and `--skip-decrypt-check`
        # skips the check entirely — but the only channel that survives to a
        # machine consumer: the count used to ride in the `stage` event's extra
        # fields, which the GUI's decoder drops, and the detail existed only as
        # console text on the JSON stream's own stdout.
        "encrypted-binaries",
        # One staged IPA handed to PlayCover for installation on this Mac:
        # `filename`, `path`, `bundle_id`, `display_name` (the app's name, for
        # "Waiting for PlayCover to install <app>…"). Emitted the moment the
        # `open` succeeds, which means the file was handed over — **not** that
        # PlayCover finished installing it: `open` returns as soon as the event
        # is delivered. The wait that follows ends in one of the two events
        # below.
        #
        # Named for what happened rather than for the verb that triggered it:
        # `--install-to-mac` describes the user's intent and is fine for a
        # command, but "installed-to-mac" as an event name asserts a finished
        # install this app cannot observe — the GUI renders off this name, not
        # off this comment.
        "handed-to-playcover",
        # After `handed-to-playcover`, PlayCover's copy of the app carries the
        # handed version and build, written since the handoff began
        # (`playcover_handoff.await_install`): `bundle_id`, `version`,
        # `display_name`, and what Graft did to the app's PlayCover settings
        # once it was installed: `settings_disabled` (the keys Graft's
        # first-handoff defaults turned off: "keymapping", "playChain") and
        # `settings_restored` (keys PlayCover changed that Graft put back),
        # each a list, empty when nothing. Exit 0.
        "playcover-installed",
        # The wait for that ran out (`waited_s`, seconds) with PlayCover still
        # installing or failed, or with a bundle id Graft can't look for
        # (`waited_s` 0). Not a failure: exit 0. `bundle_id`, `display_name`,
        # `settings_disabled` and `settings_restored` as above. A Stop during
        # the wait emits neither event: the handoff stands, and the process
        # exits as stopped (143). What the settings step managed on the way
        # out (only what PlayCover had already written) is said as `log`
        # lines, source `playcover`, in the same sentences.
        "playcover-install-unconfirmed",
        # `--init --account free|paid` (`account_setup`), the setup the Mac app
        # runs. One `init-step` per thing done, in order: `step` ("profile",
        # "certificate", "keychain", "files" or "config") and `detail`, a
        # sentence the app shows as it is ("would ..." under --dry-run). Then
        # exactly one `init-result`:
        #   - `account`, `config` (the path), `change` ("created", "upgraded",
        #     "switched", "unchanged" or "replaced"), `dry_run` and `summary`
        #     (a sentence);
        #   - for a paid account, `team_id`, `profile_name`, `certificate` (the
        #     .p12's common name), `device_count`, `devices` (the profile's
        #     UDIDs) and `expires` (ISO 8601, UTC); null or empty on free;
        #   - `pinned` (apps an upgrade gave `delivery: livecontainer`),
        #     `sideloads` (apps still `delivery: sideload` after a switch to
        #     free) and `steps` (a free Apple ID's steps on the device,
        #     `config.FREE_DEVICE_STEPS`);
        #   - `previous_team_id`: the team `signing:` named before a replace
        #     (`--replace`), null for every other change;
        #   - `connected`: a paid `--dry-run`'s devices connected now, each
        #     {udid, name, in_profile}: whether the profile lists it, and its
        #     name when Graft has seen it. Empty when nothing is connected, the
        #     profile lists no devices, or usbmux couldn't be asked, and on
        #     every run that isn't a paid dry run.
        # A refusal exits non-zero with its reason on stderr and no
        # `init-result`. The password is never in either event.
        "init-result",
        "init-step",
        # `--export-ipa` wrote the tweak-injected IPA, unsigned unless cyan
        # signed it (below), where it was told: `app`, `version` (the staged IPA's), `path` (absolute),
        # `filename`, `size_bytes`, `tweaks` (the app's, as config.yaml lists
        # them), `replaced` (a file was there and `--overwrite` replaced it),
        # `dry_run`, `fakesigned` (cyan fakesigned it: the app's
        # `export_fakesign`) and `signed_with_entitlements` (cyan merged the
        # app's `export_entitlements` into the main binary, which signs it ad
        # hoc, fakesigned or not). Emitted once the file is in place, as the export's
        # last event before `build-end`; under `--dry-run` it says where the
        # file would go, with `size_bytes` null, and nothing is written.
        "ipa-exported",
        # `--save-ipa` saved the staged IPA a build would use, byte for byte,
        # where it was told: `app`, `path` (absolute), `version` and
        # `bundle_id` (the staged IPA's), `size` (bytes), `sha256` (of the
        # bytes written), `source` (the staged file it copied), `replaced`
        # (a file was there and `--overwrite` replaced it) and `dry_run`.
        # Emitted once the file is in place. Under `--dry-run` it says which
        # staged file would be saved and where, with `size` the staged
        # file's and `sha256` null, and nothing is written.
        "ipa-saved",
        # `--inspect-ipa`: one per run, reading the IPA in place and writing
        # nothing. `ok` true: `path`, `filename`, `size_bytes`, `bundle_id`,
        # `version` (null when the plist has none), `display_name`
        # (CFBundleDisplayName, else CFBundleName, else the bundle id) with
        # `name_source` (`display_name`, `bundle_name` or `bundle_id`),
        # `suggested_name` (the key an add would write now, de-duplicated:
        # `config.free_app_key`), `minimum_ios`, `device_family` (`iphone`,
        # `ipad`, any other as its number in text), `encrypted` (null when
        # not judged), `decrypt_ready` (only when encrypted: this Mac could
        # decrypt it now, from files alone), `configured_as` (the app with
        # that bundle id, case-folded as Search matches, or null),
        # `bundle_id_case_differs` (that app's bundle id differs from the
        # file's in case, so `--provide-ipa` can't stage it for that app)
        # and `builds_from_instead` (the version builds would use rather
        # than this file once staged, or null). `ok` false: `path`,
        # `filename`, `reason` (`missing`, `not-allowed`, `not-ipa`,
        # `damaged`, `no-app`, `bad-info`, `unsafe-links`, `bad-layout`)
        # and `message`, then exit 14. `bad-layout` (two apps, a name
        # twice, a name unzip would rewrite) is the one whose `message` the
        # app shows: it names what's wrong in words for anyone.
        "ipa-info",
        # An IPA staged in the cache: `app`, `bundle_id`, `version`,
        # `filename`, `path`, `size_bytes`. From `--provide-ipa` (and
        # `--add-app-manual --provide-ipa`) also `builds_from_instead`: the
        # version builds use rather than this one (a newer copy staged, or the
        # version the app is held at; `ipa-info`'s rule), null when they use
        # this one, as with `--hold`. A get's has no such field.
        "ipa-provided",
        # Which LiveContainer the IPA was pushed into, when more than one is
        # installed. The count used to ride in the `stage` event's extra fields
        # (dropped by the GUI's decoder) with the detail as console text on the
        # JSON stream's own stdout — so under --json the user had no way to
        # learn they were importing from the wrong container, and concluded the
        # tweak hadn't built. Same shape, and same reason, as
        # `encrypted-binaries` below.
        "livecontainer-choice",
        # LiveContainer itself, managed by `lc_manage` — see that module.
        #
        # `lc-status`: one per device asked about, always, unreachable or not
        # (`reachable: false` + `error`): `udid`, `instances` [{bundle_id,
        # version, role: primary|2|3|legacy, wildcard_signed}], `managed_by`
        # (graft|altstore|unknown), `latest` {version, channel} or null
        # when the lookup failed, `update_available`, and `sources` — the two
        # AltStore source URLs, so the GUI can offer the one to add without
        # spelling it itself. `certificate_pushed`: a certificate
        # `--lc-push-cert` recorded putting in a LiveContainer still
        # installed, not yet taken off by `--lc-clean` (the app's reminder,
        # spec §5c); false when unreachable. `free_setup_steps`:
        # `config.FREE_DEVICE_STEPS`, for the app's Set Up LiveContainer sheet.
        "lc-status",
        # `--lc-install`'s progress: `udid`, `instance` (null for the shared
        # fetch), `step` (fetch|prepare|profile|sign|install), `detail`.
        "lc-install-progress",
        # The install of `instance`/`bundle_id` has run ~20s: iOS has staged
        # it behind a running LiveContainer and applies it only when that is
        # closed. `message` is the sentence to show. Emitted at most once per
        # instance, and the verb keeps waiting.
        "lc-install-waiting",
        # One instance installed and recorded: `udid`, `bundle_id`, `instance`,
        # `version`, `channel`.
        "lc-installed",
        # The .p12 is in the primary instance's Documents: `udid`,
        # `bundle_id`, `path`, and `note` — that it stays there, readable by
        # guest apps, until `--lc-clean --cert-only` removes it.
        "lc-cert-pushed",
        # What `--lc-clean` removed (`removed`, names) and how many other
        # files it left alone (`kept`).
        "lc-cleaned",
        "log",
        # One `--check` row: `name`, `ok`, `detail`, `install`, and `hint` /
        # `action_key` when there is one. `install` is on every row: the exact
        # command that installs what a failing tool row found missing
        # ("brew install zsign"), or null — for a passing row, a row that is
        # not a tool, or a builtin. The hint still says "install with: <it>"
        # for a reader that predates the field. `info: true` marks a row that
        # reports a fact rather than passing a test (a free Apple ID's
        # account row, or no device connected, "not connected"); it is always
        # `ok`. A tool row that was found carries
        # `source`: where `tools.resolve` found it ("bundled", "PATH", ...).
        "preflight-check",
        # `ok_count`, `fail_count`, and `account` (`"free"` or `"paid"`),
        # so the mode is known even for a config with no apps.
        "preflight-end",
        # `--set-portal`'s answer (`setup_portal.set_portal`): `key_id`,
        # `issuer_id`, `key_file` (where the .p8 was copied) and `devices`, how
        # many iOS devices App Store Connect listed when the key was checked.
        # Never anything from inside the key. A key that fails the check is a
        # non-zero exit with nothing written, and no event.
        "portal-set",
        # `--clear-portal`'s: `removed`, whether there was a key to remove, and
        # `key_file`, the .p8 it named (left on disk), or null.
        "portal-cleared",
        "prune-end",
        "repo",
        "repo-added",
        "repo-package",
        "repo-packages-end",
        "repo-refresh-start",
        "repo-removed",
        "repos-end",
        # A build's step, {name, status}. The `cyan` stage's `end` also has
        # `options_applied` (the set advanced options, `app_options.FIELDS`, this
        # build gave cyan) and `options_skipped` ([{field, reason}]: set, and
        # not used by this build's target).
        "stage",
        # One IPA sitting in cache_dir, as its own Info.plist describes it:
        # bundle_id, version, display_name, filename, path, size_bytes, and
        # `preferred` — whether this is the file a build would reach for when
        # two versions of one app are staged. Emitted once per readable file
        # by `--staged-ipas`; unreadable files are skipped, exactly as
        # `find_in_cache` skips them.
        #
        # `stripped` is the bundle paths a dump removed to make this IPA
        # verify, and `lost` the plain-language capabilities that went with
        # them. `lost` is **absent** rather than empty when the sidecar
        # predates that field, because an empty list is the different claim
        # that something looked and found nothing worth naming. See
        # `ipa_inspect.StrippedNote`.
        "staged-ipa",
        # One staged IPA removed from the cache, by `--delete-staged`:
        # `filename`, and `also_removed` naming the `.stripped.json` sidecar
        # when there was one. Emitted after the removal, so its presence means
        # the file is gone rather than that it was asked for.
        "staged-ipa-deleted",
        # `--delete-staged` refused: the file is the last one some configured
        # app can build from, and `used_by` names which apps that is — the
        # same shape `tweak-in-use`'s `used_by` carries, and for the same
        # reason: `_do_delete_tweak`'s own comment records that recovering
        # this list by scraping the "is the only staged IPA for: ..." stderr
        # sentence was a shipped defect once already, and rewording that
        # sentence would silently degrade a GUI button while every test kept
        # passing. Emitted just before the refusal is raised.
        "staged-ipa-in-use",
        # The sentinel. A cache with nothing in it emits this alone, so the
        # GUI can tell "no IPAs staged" from "the listing never ran".
        "staged-ipas-end",
        "tweak",
        "tweak-attached",
        "tweak-deleted",
        "tweak-detached",
        # `--settings`' answer, and the echo after `--set-settings`,
        # `--set-portal` and `--clear-portal`: the `SETTINGS` keys, `paths`
        # (on `--settings` only), `parse_error`, `paths_are_defaults`, and
        # `app_store_connect` — null, or {key_id, issuer_id, key_file,
        # key_file_exists}; never the key itself — and `graft_version`, this
        # CLI's own version, which the pane shows so the app need not spawn
        # `--version` for it.
        "settings",
        "settings-updated",
        "tweak-in-use",
        # One per library file: the version it holds against the newest
        # published for the same package id. Emitted for every file, including
        # ones nothing publishes (anything built from source), because "we
        # looked and found nothing" and "we never looked" have to be
        # distinguishable from the GUI's side.
        "tweak-update",
        "tweak-updates-end",
        "tweak-updated",
        # `--check-update`'s answer, exactly once, worked or not (the same
        # keys either way): `ok`; `current`, the version compared against;
        # `latest`, the latest published release's version without its "v",
        # and `url`, its page (both null on a failure); `update_available`;
        # `needs_macos`, the macOS the latest release needs when a download
        # found this Mac's older (`update_available` is then false), else
        # null; and on a failure `reason` (offline|timeout|http|malformed), `status`
        # (the HTTP status, or null) and `message`, the sentence Help › Check
        # for Updates… shows. `release_check.event` builds it.
        "update-check",
        # `--download-update`'s progress, the same keys every time: `step`
        # ("download" or "verify"), `version` (the release's), `received` and
        # `total` (bytes, while downloading; null while verifying) and `check`
        # (while verifying: archive|bundle|architecture|signature|requirement|notarization,
        # `app_update.CHECKS`; null while downloading).
        "update-progress",
        # `--download-update`'s answer, exactly once, worked or not (the same
        # keys either way): `ok`; `current`, the version compared against;
        # `version` and `app_path`, the verified Graft.app waiting in the
        # cache (both null on a failure); `url`, the release's page, which the
        # app links when it can't install; and on a failure `reason`
        # (`app_update`'s names) and `message`. `app_update.download_event`
        # builds it.
        "update-download-end",
        # `--install-update`'s answer, exactly once: `ok`; `version` and
        # `log` (the helper's log file) once the helper is started, which
        # waits for Graft to quit; `helper_pid`, its pid (null when none was
        # started), which the app stops if it takes its quit back; `relaunch`;
        # and on a failure, when nothing was started, `url`, `reason` and
        # `message`.
        # `app_update.install_event` builds it.
        "update-install",
        # `graft --update`'s plan (`update_plan.payload`), first and once:
        # `quick` (the background form: usbmux's list only, readiness
        # "likely"), `checks_failed` (it asked the App Store or canister.me
        # and neither answered, as when offline: every app then looks up to
        # date and isn't, `update_plan.checks_failed`) and `apps`, one per
        # app the command covers: `app`,
        # `display_name`, `store` {from, to, skipped_reason, lookup_failed
        # (the lookup got no answer; false for an app the App Store doesn't
        # list, whose skipped_reason is the same)}, `tweaks`
        # [{filename, name, from, to, unchecked, lookup_failed (canister.me
        # couldn't be asked for it; `store`'s "couldn't check the App Store"
        # is a failed lookup or an app the App Store doesn't list),
        # stale_index (unchecked because its repo's index is past 24 h),
        # lookup_error (unchecked because canister.me answered with
        # something that can't be used: why, or null; an unchecked tweak has
        # exactly one of these three), also_affects}],
        # `install`,
        # `install_skipped_reason`, `manual_install` (the install is offered
        # for the person to press, not run on its own: spec §11.1),
        # `blocked_reason` (set only when no target with something to do can
        # run: their reasons, joined with "; "), `readiness` ("checked" or
        # "likely"), `readiness_note` (what a quick plan shows without
        # blocking, or null), `targets`, `nothing_to_do` (waiting and blocked
        # work count as work) and `actionable` (something to do now, on a
        # target that can take it: the sidebar's indicator, Update All's
        # count) and `attached_tweaks` [{filename, package_id, version}]
        # (every tweak the config attaches, with the library file's version:
        # this Mac's facts, where `tweaks` names only those with something
        # to say). `targets` is every device the app was delivered to (spec
        # §11.3), the default first, then by name, less those dropped with
        # `--drop-update-target`: {udid, device_name, delivery, lc_bundle_id,
        # install (it installs in this run), install_skipped_reason,
        # manual_install, kind (its delivery state: never, stale, current or
        # unknown), connected (on usbmux as the plan was made: for every
        # target, where `waiting` and `install` are worked out only for one
        # with work), waiting (the sentence when its device isn't
        # connected), blocked_reason, readiness, readiness_note}. A get is
        # planned when `store.to` is set and `store.skipped_reason` isn't.
        # `--plan` emits this alone.
        "update-plan",
        # One step of an update starting, ending or skipped: `app` (null for
        # the shared tweak step), `step` ("tweaks", "get", "build", or
        # "install", once per target), `status` ("start", "end" or
        # "skipped"), `detail` (the version a get fetches, the device a build
        # installs on first, why a step was skipped, the error that ended it,
        # or null), and for an install its target's `udid` and `device_name`
        # (null for the other steps) and `waiting` (true when it ended or was
        # skipped because its device isn't connected). The first target's
        # install is the build's own, so its start and end come inside the
        # build's; each other target's wraps the push or install of the same
        # archive. A get or build that fails skips each install it would have
        # made, with why; a device unplugged since the plan skips its install,
        # or one unplugged during it ends it, with the waiting sentence. The
        # step's own events (the get's `appstore-stage`, `tweak-updated`, the
        # build's) pass through between its start and end.
        "update-step",
        # A Stop arrived while a step that must finish was running: a push
        # into LiveContainer, an install, or a tweak's move and re-point.
        # `app` (null for the tweak step) and `step` ("lc-push", "install" or
        # "tweaks"). That step finishes, then the command stops. Once per run
        # (`stop_deferral`).
        "update-stopping",
        # One app's result: `app`, `ok` (every target that isn't waiting is),
        # `stopped`, `done` and `left` (steps, spelled as `update-step`
        # spells them), `error` (why it didn't finish: a block, a refusal, a
        # failure, or "not started"; null when it finished or was stopped),
        # and `targets`, one per plan target in order: {udid, device_name,
        # ok, error, left, waiting} (a target a Stop kept from starting: ok
        # false, error null, left ["install"]; one whose device isn't
        # connected: waiting true, ok false, error the waiting sentence, left
        # ["install"]). `graft --update` again resumes at `left`, and installs
        # only where the app isn't current.
        "update-app-end",
        # The run's summary, last: `ok` (every app it covered was updated),
        # `stopped`, the apps `updated`, `failed`, `blocked` and
        # `not_started`, and `waiting` (how many targets wait for their
        # device).
        "update-end",
        # `--drop-update-target`: Update stopped installing `app` on `udid`
        # (`device_name`, or null) until it's delivered there again.
        "update-target-dropped",
    }
)

# ---------------------------------------------------------------------------
# Who consumes each event
# ---------------------------------------------------------------------------
#
# `EVENT_TYPES` says what the CLI may put on the wire. It said nothing at all
# about whether anybody reads it, and that silence is what let `device-error`
# exist for months: registered here, emitted on every `--devices` call, and
# absent from `CLIContract.eventsHandled` — so the GUI's `try?` line decoder
# dropped it, `--devices` exited 0, and a phone that usbmux saw but could not
# describe simply vanished from the picker with no explanation anywhere.
#
# So every registered event must now be accounted for exactly once:
#
#   EVENT_TYPES == CLIContract.eventsHandled | CLI_ONLY_EVENTS
#
# `tests/test_cli_event_contract.py` asserts that partition against the Swift
# source, and `--describe` publishes the dict below so the Swift side can assert
# the same thing from its end against the *installed* CLI. There is deliberately
# no third bucket for "the GUI will get to it": an event nothing renders is
# invisible however well it is documented, and a backlog is where that becomes
# a permanent address.


# Events the GUI is not expected to decode, with the reason each is CLI-only.
# An entry here is a claim that no user-visible state depends on the event —
# not a license to ignore one. `CLIContract.cliOnlyEvents` declares the same set
# on the Swift side and the contract test checks the two agree, so this cannot
# become a place to park an event the GUI simply has not got to.
CLI_ONLY_EVENTS: dict[str, str] = {
    "cli-contract": (
        "the handshake itself. `--describe` prints this one event and exits; it "
        "is consumed by CLIContractTests and by tests/test_cli_describe.py, "
        "never by a view. A GUI that rendered it would be rendering the schema."
    ),
    "jit-prepared": (
        "`--jit-prepare`'s answer. The app never runs it: Open with JIT sets the disk image "
        "up inside `--jit`, and says so step by step with `jit-step`."
    ),
    "jit-plan": (
        "`--jit --dry-run`'s plan, for an agent or a person in Terminal. The app never "
        "previews Open with JIT; its sheet says what will happen in its own words."
    ),
    "xcode-tv-team": (
        "`--xcode-tv-team`'s answer, for an agent or a person in Terminal. The app checks "
        "Xcode's setup again after it saves a team, and that check's `team_saved` says so."
    ),
}

# The other side of the partition: every registered event some front-end is
# expected to decode. Derived, never listed, so it cannot drift from the two
# declarations it is the difference of.
#
# `cli._warn(..., carried_by=…)` is what reads it. Suppressing the `log` half of
# a warning is only safe if a *handled* event carries the same fact, and this is
# the set that makes that claim checkable rather than a comment. Naming a
# CLI-only or unregistered event there would suppress the one channel the GUI
# renders in favour of one it never decodes — a warning that exists nowhere.
GUI_EVENTS: frozenset[str] = EVENT_TYPES - frozenset(CLI_ONLY_EVENTS)

# ---------------------------------------------------------------------------
# Stage names
# ---------------------------------------------------------------------------
#
# The `stage` event carries a `name`, and that name is a second vocabulary
# hiding inside the first. `EVENT_TYPES` proves the GUI will recognize the
# *event*; it says nothing about the string inside it, and the GUI reads one of
# those strings for meaning rather than for display.
#
# `CLIContract.Stage.decryptionCheck == "verify"` is that reader.
# `ConfigStore.note(_:forBuildOf:)` treats `verify`'s `status: "end"` as the
# only signal that the cryptid-0 check reached a verdict — the CLI emits
# `encrypted-binaries` when it finds something and nothing at all when it
# doesn't, so "the check ran and the IPA is fine" has no event of its own. It
# is this stage ending without one. Rename the stage and no test fails, no line
# is dropped, nothing logs: the GUI simply never sees a verdict, and a card
# reading "N binaries are still encrypted — will crash on launch" stands
# forever over an IPA that is fine.
#
# So the names get the same treatment the event types get: registered here,
# enforced by `_line` raising on an unregistered one, published by `--describe`,
# and asserted from both sides.
#
# This set is deliberately *exactly* what the CLI emits, not a permit list of
# what it may emit — `tests/test_cli_stage_contract.py` asserts the equality
# against a parse of the package. A superset would be worse than nothing here:
# the Swift assertion asks "is the name I depend on one the CLI emits", and a
# stale entry left behind by a rename would answer yes about a name that has
# not been on the wire since.
STAGE_NAMES: frozenset[str] = frozenset(
    {
        # Stage 2 — download or reuse the cached IPA.
        "acquire",
        # Stage 4 (livecontainer delivery) — zip the tweaked .app.
        "archive",
        # Stage 3 — inject the tweaks with cyan.
        "cyan",
        # Stage 4 of `--export-ipa`, its last — write cyan's output, unsigned,
        # where the user chose. An export has no sign, archive or delivery stage.
        "export",
        # Stage 5 (sideload delivery) — install over usbmux (`device_install`).
        "install",
        # Stage 5 (livecontainer delivery) — push the IPA over usbmux,
        # which reaches a Wi-Fi-paired device as readily as a cabled one.
        "lc-push",
        # Stage 4 (sideload delivery) — zsign.
        "sign",
        # Stage 2.5 — the cryptid-0 decryption check. The one name the GUI
        # reads for meaning; see the note above before renaming it.
        "verify",
    }
)

# App-option fields stored under an app's `cyan:` block in config.yaml. The
# last nine are the advanced options (`app_options.FIELDS`).
CYAN_OPTION_FIELDS: frozenset[str] = frozenset(
    {
        "display_name",
        "keep_bundle_id",
        "strip_extensions",
        "strip_supported_devices",
        "compression_level",
        "app_version",
        "minimum_ios",
        "icon",
        "info_plist",
        "export_entitlements",
        "remove_watch_app",
        "enable_documents",
        "export_fakesign",
        "thin",
    }
)

# Every field name that can appear in an `app-updated` event's `changed` list.
# `_do_set_app_options` builds `changed` from exactly these names and refuses
# to run if its own parameter set drifts from them, so `--describe` advertises
# what the CLI can actually report rather than a hand-maintained copy.
#
# Swift's ConfigStore.updateAppOptions reconciles the fields it requested
# against `changed` and throws when one is missing, so a spelling drift here
# turns a successful write into a spurious "graft didn't apply X".
#
# Built from CYAN_OPTION_FIELDS rather than restating it: a typo in the cyan
# set would otherwise put a field in `changed` that never reaches the cyan
# block on disk — success reported for a value that was never written.
# Composing them means such a typo lands in this set too, where
# _do_set_app_options' parameter-set check catches it immediately.
APP_OPTION_FIELDS: frozenset[str] = CYAN_OPTION_FIELDS | frozenset(
    # Stored at the app's top level, not under `cyan:`. `lc_bundle_id` is the
    # app's LiveContainer pin, set by `--lc-bundle-id` and cleared by
    # `--no-lc-bundle-id`; either one reports it changed. `auto_profile` is
    # `--auto-profile` / `--no-auto-profile` (C-AUTOPROFILE). `store_country`
    # is `--store-country`: the App Store the app's lookups ask.
    {"preferred_version", "delivery", "lc_bundle_id", "auto_profile", "store_country"}
)


class JsonEmitter:
    def __init__(self, stream: TextIO | None = None, tee: TextIO | None = None) -> None:
        """Emit one JSON object per line to `stream` (defaults to stdout).

        If `tee` is provided, every event is also written there — used to persist
        a per-build log file to disk while still streaming live to the GUI.
        """
        self.stream = stream if stream is not None else sys.stdout
        self.tee = tee

    def _line(self, event_type: str, fields: dict[str, Any]) -> str:
        if event_type not in EVENT_TYPES:
            raise ValueError(
                f"unregistered event type {event_type!r}: add it to "
                "EVENT_TYPES (and to CLIContract.eventsHandled on the Swift "
                "side if the GUI should react to it)"
            )
        # Raises rather than warns, for the same reason the line above does and
        # one more. A warning is invisible to the only consumer that matters:
        # under `--json` the GUI reads stdout and decodes with `try?`, and
        # anything written to stderr instead never reaches it — that is exactly
        # how `device-error` stayed hidden for months. "Warn" here would mean
        # "say nothing", which is the defect this registry exists to close.
        #
        # The counter-argument is that a `stage` event is on the path that
        # installs software to a phone, so raising can abort a real build. It
        # can — but a stage name is a string literal in cli.py, never derived
        # from user input (`test_every_stage_name_the_cli_emits_is_registered`
        # asserts that literalness), so an unregistered one is not a runtime
        # condition a user can hit. It is a source mistake that fires on the
        # *first* build anybody runs, in development, before a release. And the
        # build it aborts is one whose "will crash on launch" card the GUI can
        # no longer get right, which is not a build worth finishing quietly.
        if event_type == "stage":
            name = fields.get("name")
            if name not in STAGE_NAMES:
                raise ValueError(
                    f"unregistered stage name {name!r}: add it to STAGE_NAMES. "
                    "If you renamed a stage, check CLIContract.Stage on the "
                    "Swift side — ConfigStore reads `verify` for the "
                    "decryption verdict and a rename there fails silently."
                )
        return json.dumps({"type": event_type, **fields}, separators=(",", ":")) + "\n"

    def emit(self, event_type: str, **fields: Any) -> None:
        line = self._line(event_type, fields)
        self.stream.write(line)
        self.stream.flush()
        if self.tee is not None:
            self.tee.write(line)
            self.tee.flush()

    def emit_to_tee(self, event_type: str, **fields: Any) -> None:
        """Write one event to the tee alone, replaying it into a late log file.

        A build's tee log is opened *after* the build has started, because the
        directory it lives in can fail to open and that failure has to be
        reportable as a build-end — which means the first event of every build
        is already on the wire before the file exists. Replaying it here is what
        keeps the saved log a complete record: the GUI renders a replayed log
        from `build-start` onwards, and one that begins mid-build has no header.
        """
        if self.tee is None:
            return
        line = self._line(event_type, fields)
        self.tee.write(line)
        self.tee.flush()
