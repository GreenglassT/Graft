# Changelog

What changed in each release of Graft, newest first. Each release's download
is on [GitHub Releases](https://github.com/GreenglassT/Graft/releases).

## 2.8.1 (2026-12-22)

Fixes for Apple TV on a free Apple ID, and for buttons that looked ready
while Graft was busy.

### Changed

- On a free Apple ID, Settings' account line reads "Free Apple ID", and its
  detail says iPhone and iPad apps run in LiveContainer and Apple TV apps
  sign through your own Xcode.
- In Edit App, an Apple TV app's automatic profile switch on a free Apple ID
  says "With a free Apple ID, Xcode makes an Apple TV app's profile."
- Edit App's empty Version number and Minimum iOS fields show "App's own". A
  version number that breaks the format rule says so on its own line under
  the field, and the form's groups sit on the sheet's background.
- Add Apple TV is as tall as each pairing step needs, up to 480 points, so
  its buttons stay on screen in the smallest window. Longer content scrolls
  above them.
- Messages from the command line read as sentences in Edit App and Tweaks,
  a crash's message keeps its detail, and Builds' "wait for it to finish"
  note names the app.

### Fixed

- On a free Apple ID, pairing an Apple TV ignores an App Store Connect key
  left in Graft's settings, and never sends you to Apple's developer
  website.
- With more than one Apple TV, each TV's page and Settings show that TV's
  own Xcode setup, and Build & Install is judged for the TV the build goes
  to. The Default Apple TV picker locks only while the Xcode or Apple ID
  steps need setup.
- When a build waits on Xcode setup for an Apple TV that isn't the default,
  its line names that TV, and Open <TV>'s page goes to it.
- Leaving a page while the Xcode checklist checks leaves no failure behind,
  and coming back checks again. A failed check offers Try again, in the
  header, and on the row "The Apple TV paired in Xcode" when Xcode's device
  list can't be read. A new Default Apple TV is checked right away.
- When Xcode's device tool answers with nothing, Graft says it couldn't read
  the device list.
- Building an Apple TV app on a free Apple ID without installing checks
  Xcode's setup for the TV the app is signed for.
- A build's warning about features an Apple TV app won't have leaves out the
  beta-reports entry, which isn't a feature.
- When an Apple TV app asks for an app group its profile doesn't grant, the
  warning that it will probably crash leaves out the advice to run it in
  LiveContainer, which runs only on iPhone and iPad.
- When an Apple TV app asks for more memory than its profile allows, the
  warning says tvOS may close it.
- On a free Apple ID, Add App takes an Apple TV IPA once Xcode and its Apple
  ID are set up, with several Apple TVs and no default, or with the default
  TV's own steps still to do.
- After you switch to another free Apple ID team, the weekly re-sign signs
  the Apple TV app under the new team. The TV gets it as a second copy, as a
  fresh build would, and you can delete the old one.
- An Apple TV app whose 7 days end while another build runs is signed again
  as soon as that build finishes, with one TV or several.
- Cleaning up old builds keeps the archive each Apple TV app needs for its
  re-sign, at any keep setting.
- Forgetting the last Apple TV ends Graft's background re-sign work for it.
- While a device check runs, Build & Install, Build without installing,
  Build for this Mac and the App menu's Build wait, and their tooltips say
  why.
- An update waiting for a device reads its plan again at the next device
  listing when the last read failed.
- An app page's tweak rows fill in after a tweak library read failed in
  Canister or Repos.

## 2.8 (2026-12-19)

An Apple TV takes apps on a free Apple ID, through your own Xcode.

### Added

- **Free Apple ID through Xcode.** With Xcode 26 or later and your Apple ID
  in it, Graft builds and installs Apple TV apps on a free Apple ID. Xcode
  makes the signing certificate and a 7-day profile, and registers the TV
  with your free team on the first build. Graft reads Xcode and never
  changes it, and never asks for your Apple ID password or a code. Settings
  › Apple TV says Ready or Needs setup, with a checklist of what's left:
  Xcode installed, Xcode opened once, a free Apple ID in Xcode, the Apple TV
  paired in Graft, the Apple TV paired in Xcode, and a tvOS that Xcode
  supports. Each row says what to do, a row that waits on one above it too,
  and the Apple ID row names the free team Graft uses. A step done in Xcode
  has a link that opens Xcode or its page in the Mac App Store, and for
  pairing in Graft, Add Apple TV… is the button above the checklist. With
  several free Apple IDs in Xcode, you choose one by its team ID. On a free
  Apple ID with an Apple TV, Graft checks as its window opens, on the pages
  that need it, and when the window comes forward.
- On a free Apple ID, Add Apple TV… shows the checklist above pairing, and
  an Apple TV's page shows it where a paid account's has the
  developer-portal steps. The Default Apple TV, an Apple TV IPA in Add App,
  and Build & Install and Reinstall… of an Apple TV app wait for the
  checklist, and say "Checking Xcode…" until the first check answers, then
  "Finish setting up Free Apple ID through Xcode in Settings › Apple TV.",
  with Open Apple TV settings where there's room. The Default Apple TV opens
  when the checklist asks for one.
- On a free Apple ID, the first-run setup ends with where Apple TV setup is,
  and Settings › Apple TV leaves out the tvOS profile, which only a paid
  account uses.
- When an Apple TV app's extensions need more of the week's 10 App IDs than
  are left, Graft asks "Install without its extensions?", and Install
  without extensions builds it again for the same TV without them. In Update
  apps, the app's line says Build & Install on its page can do that.
- When the free Apple ID in Xcode also signs your LiveContainer, Settings
  says "This Apple ID also signs LiveContainer. A separate free Apple ID in
  Xcode keeps them from replacing each other's certificates."
- An Apple TV's page shows when each free-signed app stops opening, with
  Re-sign. Once its 7 days end, the line reads "Stopped opening. Re-sign to
  fix.", and while Graft is open it signs that app again on its own and
  reinstalls it, if the TV answers, but leaves alone an app you deleted from
  the TV. Reinstall and Update sign an expired app again too.
- For agents: `--xcode-tv-status` reports the checklist as
  `xcode-tv-status`, with `team_saved`; `--xcode-tv-team` chooses among
  Xcode's free teams; `--resign-tv` signs an app again, and `delivery-state`
  carries `profile_expires`; a build and `--update` take `--no-extensions`.

### Changed

- Graft's purple comes in two shades. Button titles, links and menu choices
  use the light one, which reads on the dark background. Filled buttons,
  checkboxes, switches and segmented controls use the deeper one under their
  white text and marks.
- A selected row, focus rings and selected text use Graft's purple when the
  Mac's accent color is Multicolor. Other accent colors are left as they
  are.
- An update's headline says which devices it's for ("· for iPhone 15 Pro and
  Example TV").
- Canister and Repos mark a tweak that's already downloaded with
  "Downloaded", and its tooltip names the file. The mark follows a download
  as it finishes. Repos' selection looks like the other panes'.
- On a device's page, copies of LiveContainer on one version share one line,
  with a dim "N copies on this device: …" line under it. Copies on different
  versions, and wildcard-signed or legacy copies, keep a line each.
- Every app's letter tile is made from the name the sidebar shows, so two
  screens show the same initials.
- Rows on a device's page highlight under the pointer.
- Add App's search hint sits under the search field.
- While another app builds, updates, re-signs or reinstalls, an app's page
  says what it's waiting for, and Build for this Mac waits too.
- Errors and hints from the command line read as sentences in the app.

### Fixed

- An update that waits for a device is read again when the window lists that
  device, at most every 10 minutes, so the app's page offers the install
  once the device is back.
- Settings' checks run again when an app's delivery, LiveContainer bundle
  ID, profile, platform, bundle ID or Developer Mode need changes, and when
  an app is added or removed. Switch all runs them once.
- When LiveContainer isn't on a device, a LiveContainer app on that device's
  page says when it was delivered, and its tooltip says what's missing.
- An app's status line names Get latest from App Store or Get (free) only
  while that button can run.

## 2.7 (2026-12-14)

Screens use fewer words and one voice, so each one's main action and state
are easy to find. Every warning keeps its fact.

### Changed

- **An app's page.** A build card at the top holds the device the next
  build goes to, with Change, and Build & Install and its options at the
  right end of that row, or under the device in a narrow window. Under
  them are one status line, such as "Up to date · delivered 2m ago", "Out
  of date", "Not delivered" or "Status unknown", with Check device for a
  LiveContainer app, and links for Build without installing, Build for
  this Mac (with Get PlayCover when PlayCover isn't installed) and Open
  with JIT…. While Build & Install waits for an IPA, another app's build,
  an update or Open with JIT, or while an IPA is being added, the status
  line says why, such as "Needs an IPA: drop one below or use Get latest
  from App Store.", and the status it stands in for is its tooltip. With
  no IPA, the status line names the button the App Store's row shows, and
  that button is the filled one: Get latest from App Store, or Get (free)
  for a free app the Apple ID doesn't have yet. When the row shows Open in
  App Store, or the page has no App Store, the line mentions only the drop,
  and Open in App Store isn't filled. An update line or a problem sits
  under the card, with Update… right after the update it offers. With an
  update, or with no LiveContainer on the device the page builds for, the
  status line says only when the app was delivered, such as "Delivered 2m
  ago", never Up to date, and a device's page says the same of an app with
  an update due there. Edit App… is at the right of the page's header.
- **Delivery.** On a free Apple ID, a Sideload app's device line has Switch
  to LiveContainer; with a paid account, the line for a device without
  LiveContainer has Switch to Sideload. Each makes the change Edit App's
  Delivery makes. Beside "LiveContainer isn't on …", the LiveContainer
  button is named as on the device's page: Install LiveContainer… with a
  paid account, Set up LiveContainer… on a free Apple ID. After Switch to
  a free Apple ID…, the result lists the iPhone and iPad apps still set to
  Sideload, with Switch all to LiveContainer (Switch to LiveContainer for
  one), which asks first and is the filled button until none is left.
- The IPA section shows the version, its size and the App Store's version,
  with Replace IPA…, Export IPA…, Save IPA… and a ⋯ menu for Get again, Get
  an older version… and Check the App Store. A held app has a "Held at
  1.2.0" chip. Tweaks is under the IPA section, and each is the page's full
  width. The build log shows after a build since Graft opened.
- **A device's page** shows Storage, Battery and Developer Mode, one status
  for each app from Graft, and LiveContainer on one line ("LiveContainer
  3.4.0 · up to date" or "LiveContainer not installed"), with a ⋯ menu that
  holds Remove certificate and IPAs… and a button named for what the device
  needs. With a paid account it's Install LiveContainer…, Update
  LiveContainer… (filled, when a newer release is out) or Set up
  LiveContainer…; a free account sees Set up LiveContainer…. A click on an
  app from Graft opens its page, and the row is highlighted under the
  pointer. Refresh, a small button in the page's header, reads the device,
  its apps' status and LiveContainer again. With a paid account, Copy UDID is a
  small button after the device's iOS version, for registering it at
  developer.apple.com; it's in the name's context menu on either account.
  The JIT section shows only while an app is open with JIT, when a disk
  image Graft set up can be removed, when the disk image can't be read, or
  on an iOS Graft hasn't been tested on.
- **Settings** is one page in six groups: Checks, Account and signing, App
  Store, Builds, Updates and Other. When every check passes, Checks is one
  line, with Show and Check again. With a free Apple ID, the paid-only rows
  stay shown, grayed, under one line that says why. Default device,
  Archived builds kept and Default Apple TV apply as soon as they change,
  and one that can't be saved says why under it. The certificate, profile
  and Team ID, and the tvOS profile, have Revert and Save right under those
  fields. A save that runs past 30 seconds is stopped, and the line under
  it says so.
- **Buttons that open Settings** say where they go, such as Open App Store
  settings, Open default device settings and Open checks in Settings, and
  Settings scrolls to that row, highlights it for a moment and moves
  VoiceOver to it. In Edit App, with changes not saved, Open App Store
  Connect key settings asks "Save changes before opening Settings?" first,
  so the changes aren't lost. If the changes have a problem that stops
  Save, there's no question: a line under the problem says to fix it or
  cancel the changes first.
- **Edit App** has five groups, with nothing folded away: General, Source,
  Installation, Modifications and Export options. Explanations are in
  tooltips, and a row that does nothing for the app's delivery has a short
  tag, such as "no effect in LiveContainer". Remove app… is in its footer,
  and asks first, as the sidebar does. After a save with warnings, Done
  asks "Save changes before closing?" over a change made since, so it isn't
  lost. An app's menu in the sidebar has Edit App… too, above Remove….
- **The sidebar.** An app's row has one chip: Update, "Out of date" for an
  app that changed since it was delivered, or else Sideload for a Sideload
  app. The Update chip opens that app's page and its update, as Update… on
  the page does, and its tooltip says a click shows the update. Update all
  is a full-size button.
- **The menu bar.** File › New App… (⌘N) opens Add App, as + in the
  sidebar does, and Graft › Settings… (⌘,) opens the Settings page. An App
  menu holds Edit App… (⌘E), Build & Install (⌘B) and Update… for the app
  whose page is showing, each available exactly when its button on the page
  is. While a sheet or an alert is open, they wait. Help › Check for
  Updates… and Remove Graft's Data… open the main window when it's closed.
- **The first run with a paid account.** A connected iPhone or iPad the
  profile doesn't list has Copy UDID and Open developer.apple.com under its
  line, as Add Apple TV has, for registering it there. Graft registers
  nothing.
- **Add App** has one Name field, the name the sidebar shows, with the
  command name under it. A search result already in Graft has an "In
  Graft" chip, as on a device's page.
- **IPAs** is the one name for the IPAs Graft keeps for builds, in the
  sidebar, its page and Settings › Folders. Rows in IPAs and Builds have a
  button for their main action: Add as app, Install on Mac… or Reinstall….
- **Tweaks** has Add tweak file… and Show in Finder, takes dropped .deb and
  .dylib files, and its Unused only filter lists the tweaks not attached to
  any app. Repos has Remove…. After a download, Canister and Repos say which
  tweak it was and where to attach it, such as "Downloaded example-tweak.
  Attach it from an app's page.", with the file's name and size in the
  line's tooltip.
- **One name for each thing.** Buttons, headings and sheet titles use
  sentence case (Set up LiveContainer…, Sign in again…, Check again, Try
  again), except the names the docs use, such as Build & Install, Export
  IPA… and Save IPA…; the menu bar keeps title case. An app on a device is
  delivered. Refresh reads information again, Check again runs checks again,
  and Try again follows a failure. Dumping from a jailbroken device is Dump:
  Dump an app, and a Dump button named for the app in the foreground.
  Updating an app is Update… on its page and Update all in the sidebar;
  updating Graft is Update Graft.
- The sheets keep each warning in fewer words: Set up LiveContainer, Set up
  decryption, Sign in to the App Store, Open with JIT, Get an older version,
  Update apps, Add Apple TV and the first run. In Set up LiveContainer, Set
  up is the filled default button, as the other sheets' main actions are:
  Return presses it while it's enabled. Opened by Install LiveContainer…
  or Update LiveContainer…, the sheet says that verb in its title and on
  that button. Set up LiveContainer keeps what was chosen for a device, the
  LiveContainers, the channel and Certificate imported, while Graft runs,
  and starts them over once an install there finishes. Open with JIT's own
  button reads Open with JIT, since it opens the app at once; the buttons
  that open the sheet read Open with JIT….
- What's New opens on the newest release after an update, with the ones in
  between behind Show earlier releases.
- For agents: hints that name an app control use the labels above, such as
  Keep bundle ID, Check again in Dump an app, the IPAs page, and Settings ›
  Account and signing for the App Store Connect key. The dump check's rows
  drop the repeated word ("frida: reachable, 112 processes"). Event names,
  JSON fields, stage names, flags, exit codes and config keys are unchanged.

### Fixed

- Settings says archived builds are kept per app version, and that older
  ones go to the Trash, as Graft keeps them.
- A setting saved while the checks run gets the checks once more after
  them, so Checks shows it as saved.
- IPAs says downloads and drops add IPAs there, not only dumps.
- A device's page says deleting a wildcard-signed LiveContainer erases its
  data, and its Developer Mode line names Build & Install on an app's page,
  where that button is.
- An iPhone or iPad page lists only iPhone and iPad apps.
- Canister shows an error when a search or a download fails.
- Tooltips use the app's own words, without internal names.
- An iPhone or iPad that's locked on Wi-Fi is named, and asked to be
  unlocked, at the install step, when it's the only device around, in Check
  device and `--reconcile`, and in the checks' devices row.

## 2.6 (2026-12-08)

### New

- **Apple TV.** Pair an Apple TV over Wi-Fi, then build and install tvOS
  apps from an IPA with a paid developer account. Add Apple TV… in
  Settings › Apple TV finds the TV on your network; type the PIN it shows.
  The TV gets its own page, with its tvOS version, Developer Mode, and the
  apps Graft installed on it.
- Graft reads an IPA's platform from its Info.plist and its main binary, so
  an Apple TV app is added as one and builds only for Apple TVs. Replace
  IPA… on the app's page, or a newer IPA dropped there, stages it and builds
  again.
- Graft never registers a device. The pairing sheet and the TV's page show
  its UDID, with Copy, and the steps at developer.apple.com when your
  developer account doesn't have it. With an App Store Connect key, Graft
  reads your registered devices again for a TV new to it, and makes a tvOS
  App Development profile for it. Settings › Apple TV keeps a tvOS profile,
  and a default Apple TV.
- The check before an Apple TV build says, in order, whether the TV
  answers, whether Developer Mode is on, whether the profile is a tvOS
  profile that includes the TV, and whether the app's minimum tvOS fits.
- Edit App locks the options an Apple TV app can't use, and says why: its
  icon, Remove the Apple Watch app, Show its Documents in Files, Strip
  supported devices, and Fakesign for Export IPA…, since TrollStore installs
  iPhone and iPad apps only. An Apple TV app's export isn't fakesigned, and
  its Edit sheet has no App Store row.
- The build bar says when only the other kind of device is around: an iPhone
  app's says "Apple TVs install Apple TV apps only.", and an Apple TV app's
  says "iPhones and iPads install iPhone and iPad apps only."
- For agents: `--pair-apple-tv` (the PIN is read from stdin), `--forget-device`,
  `--add-app-manual --platform tvos`, and `--set-settings
  --signing-tvos-profile` and `--default-tv`. `--devices` lists paired Apple
  TVs, and each device says its `device_class`, `os_version` and, for a TV,
  whether your developer account has it (`registered`). `--set-app-options`
  refuses the options an Apple TV app can't use, Fakesign included.

### Fixed

- The app page shows a save's warnings under its Saved line.
- An app's custom icon shows in the sidebar and on its page.
- The build bar and Update say a locked iPhone or iPad on Wi-Fi is connected
  but couldn't be read, as the sidebar does.

## 2.5.1 (2026-12-05)

### New

- **Save IPA… on an app's page.** Source IPA's IPA line ends in a Save IPA…
  button the size of Get Again, which saves the IPA builds use where you
  choose: the decrypted app as Graft holds it, not signed, with no tweaks and
  none of your account data, whether it came from the App Store, a drop or a
  dump. An app held at an older version saves that version. The Save panel
  suggests the app's name and version, opens in the folder you last saved in
  (Desktop the first time), and asks before replacing a file. A line under the
  button then names the file, with Show in Finder. It's for your own use. An
  IPA that's still encrypted isn't saved, and Graft says how to get one that
  isn't. Save IPA… decrypts nothing, so it works on Intel Macs too.
- Export IPA… sits beside Save IPA… on the IPA line, at the same size, and
  the line under the two says how they differ: Export IPA… adds your tweaks
  and Edit App options, ready to sign on your device; Save IPA… is the app as
  Graft holds it, with no tweaks and none of your account data.
- For agents: `graft APP --save-ipa PATH` saves the same file and emits
  `ipa-saved` with its size and SHA-256. If the staged IPA still holds Apple
  ID account data, Graft takes it out first, as a build does; otherwise the
  file is saved byte for byte. It warns when it can't tell whether the IPA is
  still encrypted.

## 2.5 (2026-12-05)

### New

- **Advanced options in Edit App.** An app's Edit sheet has an Advanced
  section for changes Graft makes to the app on every build, App Store
  updates included: the version the app reports, the oldest iOS it installs
  on, its icon, removing its Apple Watch app, showing its Documents in the
  Files app, keeping only arm64 code, and Info.plist keys you add, such as
  Allow Game Mode.
- Each option says when it does nothing for the app's delivery. An app in
  LiveContainer runs inside LiveContainer, and iOS reads settings such as
  full screen, Game Mode and Files access from LiveContainer's own
  Info.plist, so Edit App locks those for a LiveContainer app and says why.
  A saved value stays, and applies again if you switch the app to Sideload.
- An Info.plist key Graft hasn't tried for the app's delivery says Untested.
- Edit App refuses Info.plist keys Graft sets itself, such as
  CFBundleIdentifier, and names the option to use instead.
- For Export IPA…, Edit App can fakesign the IPA, for TrollStore, and add
  entitlements, which signs its main binary ad hoc. Graft says how the file
  is signed when it saves it. Sideload builds are signed with the
  entitlements your provisioning profile grants, and Edit App says so.
- Changing an option the app's delivery uses marks the app out of date, and
  the next Build & Install or update applies it.
- A build stops when an option wasn't applied, so an app is never
  delivered without it.
- The check before a Sideload build counts the Minimum iOS set in Edit App,
  and Re-install makes the same check before installing.
- For agents: `--set-app-options` takes `--app-version`, `--minimum-ios`,
  `--icon`, `--[no-]remove-watch-app`, `--[no-]enable-documents`,
  `--[no-]thin`, `--info-plist`, `--[no-]export-fakesign` and
  `--export-entitlements`, and `--describe` lists which builds use each
  one and the Info.plist keys Graft refuses.

### Add App

- Add App reads an IPA. Drop one on it, or use Choose an IPA… on From IPA,
  and Graft fills in the app's name, bundle ID and version, then adds the app
  with that IPA. On a Mac with Apple silicon where decryption is set up, an
  encrypted IPA is decrypted first; anywhere else, Add Without IPA adds the
  app on its own. An app already in Graft is offered the IPA, and isn't
  added a second time. An IPA with a link that points outside the app is refused. A
  Mac that can't get apps from the App Store opens Add App on From IPA.
  Manual is for typing a name and bundle ID.
- For agents: `--inspect-ipa` reads an IPA's details without changing
  anything, and `--add-app-manual --provide-ipa` adds an app from an IPA in
  one step, refusing what it can tell it couldn't stage before the app is
  added. Any other two verbs in one command are refused, naming both.

### Open with JIT

- **Open with JIT.** For an app that needs JIT, such as an emulator or a
  virtual machine, Open with JIT opens it on your iPhone or iPad with JIT on,
  over the USB cable. Graft closes the app if it's open, opens it again with
  a debugger attached from the Mac, and lets go when the app is done. It
  needs iOS 17.4 or later, Developer Mode, the device on a USB cable, and an
  app Graft installed signed for debugging: a Sideload app with a
  development profile, or an app in LiveContainer. In Terminal:
  `graft --jit --app <name>`.
- On iOS 26 and later, iPhone 13 and later and iPads with an M2, A16, A17
  Pro or later chip, except the 11-inch iPad Pro with M2, give JIT only to
  apps built to ask for it, and on iOS 27 every device does but the A12Z
  iPad Pros, where Graft can't tell. Nor can it for the iPad mini (6th
  generation) and the 11-inch iPad Pro with M2 on iOS 26, or from iOS 26.6
  for iPhone 12 and earlier and iPads with an A14, M1 or earlier chip; there
  it waits as if the app must ask. Graft says so before it starts, waits
  while you use the app, answers when it asks, and says whether it did.
  Apps ask in one of two ways; Graft has been tested on a device with one of
  them so far, and says so for an app that uses the other. While Graft
  waits, the Mac doesn't go to sleep when idle.
- Open with JIT sits in the app's header when there's a reason to think the
  app can use JIT on that device, and in Build options otherwise. For a
  device on the cable that's locked or doesn't trust this Mac, it says what
  to do, such as unlock it, not to plug it in. Graft opens one app with JIT
  at a time, and waits while it removes the disk image from that device.
- For an app in LiveContainer, Open with JIT uses LiveContainer's multitask
  mode: the sheet says to set Multitask to Yes for the app in LiveContainer,
  to close it first if it's already open there, then to tap it there once
  Graft says it's watching, and Graft turns JIT on for it.
- The first time after a device restarts, Open with JIT sets up Apple's
  developer disk image on it: about 18 MB from GitHub, downloaded once and
  kept on this Mac, then approved by Apple for that device, which needs this
  Mac online. Before iOS 27, Apple receives the device's chip ID and ECID
  (together they make up its UDID on recent devices), two one-time numbers,
  its board and security-domain IDs and security settings, and the disk
  image's checksums. On iOS 27, Apple receives the device's chip ID and
  UDID (which includes its ECID), a one-time number, and the disk image's
  checksums and version. Graft follows no redirect there. The disk image
  stays on the device until it restarts, and the device's page says so.
- On iOS 27, where a restart doesn't take the disk image off, the device's
  page has Remove for one Graft set up, and says when Graft set it up. The
  device reports nothing that tells one setup from another, so Graft goes
  by its own record of setting it up on that device and the version the
  device reports for it. With no record, or another version, Graft can't
  tell, and leaves the disk image on the device. Graft leaves another
  tool's unused disk image alone.
- Hide puts the sheet away and leaves one line on the app's pane, with Show
  and Stop. While Graft waits for the app to ask, Stop asks first: if the app
  asks for JIT after Graft lets go, it closes.
- Build & Install, Update & Install, Install Update, Update All and
  Re-install of an app wait while it's open with JIT, since an install would
  close it, and say so.
- If the cable comes out while Graft is attached, Graft notices within a few
  seconds and says what to do. Quitting Graft while an app is open with JIT
  asks first, then lets go of the app, and if Graft is closed some other way
  while it waits, it still lets go.
- VoiceOver announces when to tap an app in LiveContainer, the wait, JIT on,
  and how it ended.
- A device's page has a JIT section: the developer disk image (or that
  Graft couldn't read it), and whether apps on it have to ask for JIT.
- Remove Graft's Data counts the disk image Graft keeps on this Mac.
- For agents: `--jit-check` reports whether a device and an app are ready
  for JIT and changes nothing on the device. `--jit`, `--jit-prepare` and
  `--jit-remove-ddi` change the device, so ask first; each takes the
  device's lock first, so a second one stops before any Trust prompt.
  `--jit --dry-run` changes nothing there and never asks the device to trust
  this Mac. `--bundle-id com.apple.*` is refused. Exit code 23 is Open with
  JIT's.

### Jailbreak dumping

- When a dump stops at app extensions it can't decrypt, the Decrypt card's
  message names the Drop them anyway and retry button under it. After a dump that left extensions out, the card says to
  add a complete decrypted IPA on the app's Source IPA. Terminal still gives
  the commands.
- When iOS won't open an app because it's restricted, the hint names
  Screen Time's age limit for apps. An app rated above the limit in Settings ›
  Screen Time › Content & Privacy Restrictions › App Store, Media, Web & Games
  › Apps stays installed but hidden, and won't open until the limit is raised.
- On a device running frida-server 17, the frida check says Graft hasn't
  proven it there. It points to installing frida-server 16.6.6 with Set up…
  first, and calls bagbak 5 unproven.

### Fixed

- When a Sideload install is refused with
  MismatchedApplicationIdentifierEntitlement and Graft can tell why, it says
  so: a copy of this app signed differently is already installed on the
  device (the App Store's, or an earlier build signed with another team or
  profile). Delete it, or turn off Keep bundle id in Edit App to install
  alongside it.
- A Developer ID certificate, or a distribution certificate with a
  development profile, is refused at setup and before a build, saying what
  kind of certificate it is and to export an Apple Development certificate.
  A distribution certificate with an Ad Hoc or Enterprise profile is
  accepted.
- Graft checks every IPA when you add, drop or stage one, and before a
  build. An IPA with more than one app, a file listed twice (in any letter
  case), or a file name that would unpack somewhere other than it says is
  refused, saying why. A build refuses an IPA whose files wouldn't
  fit on the disk with 2 GB to spare, saying how much it needs and how much
  is free, and one with a file that unpacks to more than it says. Reading an
  IPA's details takes bounded time and memory, whatever the IPA holds.
- An IPA whose bundle ID differs from an already staged IPA's only in
  letter case, or in how an accented letter is written, is refused, so it
  can't replace that app's IPA. Adding an app with such an IPA is refused
  before the app is added.
- Text from apps, IPAs, tweaks and tools that Graft prints in Terminal,
  error and warning messages included, can't change the Terminal window:
  escape sequences and control characters are dropped, and line breaks are
  kept.
- Signing in to the App Store asks for the two-factor code even when
  Apple's answer arrives in an unusual order.
- A tweak package whose control part is compressed with zstd says this
  Mac's Python can't read it, as one with zstd-compressed contents does.
- Dropping an older IPA on an app's page says builds use the newer copy
  already staged, and offers to hold the app at the dropped version, as Add
  App does.
- A Wi-Fi iPhone or iPad that's locked, or doesn't trust this Mac, shows in
  the sidebar by the name Graft remembers for it, or as "iPhone (locked)".
- An app that isn't on the App Store says "Not on the App Store".
- After a build, the app page's main button reads Done only while the
  device has what that build sent. Once an edit changes what a build would
  send, it reads Build & Install.
- Setup's check, and every build before signing, catch a signing
  certificate Graft can't read, and say so.

## 2.4.2 (2026-11-30)

### Fixed

- A Sideload build for a device whose iOS is older than the app needs now
  stops before building, and says which iOS the app needs and which the
  device has. Update skips that device the same way, and an install the
  device refuses for it says the same, without the device's own message.
- Before a Sideload build, a check now makes sure the provisioning profile
  covers every bundle id the build will have, its app extensions included.
  A profile for one App ID used to build for minutes before the device
  refused the install with a hint about something else. Setup also warns
  when the profile chosen isn't a wildcard one.
- A build now warns when the app asks for more memory than its profile
  allows (Increased Memory Limit or Extended Virtual Addressing), since iOS
  may close such an app soon after it opens. Before, the app just closed.
- A tweak package with nothing to inject (a theme, or a package of only
  dependencies) and two tweaks with a file of the same name are now said,
  when you attach the tweak and in each build. Before, the build finished
  without a word, and the app didn't have the tweak, or had only one of the
  two files.
- Attaching, detaching or updating a tweak no longer undoes a change to the
  same app's tweaks made at the same time, such as another tweak attached
  from the app while Terminal updated one.
- Removing a file on another drive, such as a cache folder kept on an
  external disk, now moves it to that drive's Trash instead of copying it
  onto the startup disk. A copy that runs out of space no longer leaves a
  partial file in the Trash.
- A Sideload build with automatic profiles, to a device that isn't
  registered in your developer account, now stops before it starts, as
  installing LiveContainer from Graft does. It used to stop only at
  signing, after the tweaks were injected.
- Signing in or out of the App Store now clears Update's "Your Apple ID
  doesn't have this version", so another Apple ID, or one that has since
  bought the app, gets the update offered again.
- When your login shell is slow to answer as Graft opens, Graft now keeps
  using the config folder your shell set the last time (XDG_CONFIG_HOME
  and the folders beside it), instead of showing first-run setup.
- The Decrypt card has a Stop button while a dump runs, for a dump that
  stops making progress.
- When a Graft update fails to download for a reason that may pass, such as
  no internet connection, the banner now has Try Again.
- A device that stops answering after Graft connects to it, such as a
  Wi-Fi-paired phone that drops off the network, no longer holds the device
  list, a device's storage and battery, or its app list. Graft gives up after
  a minute and says so.

## 2.4.1 (2026-11-30)

### Updating Graft

- A logout, restart or shutdown with an update waiting no longer breaks the
  update. Graft leaves the install for a later quit, instead of starting it
  while the Mac logs out. Before, the install could be cut off partway, leave
  a hidden copy of the new Graft in Applications, and say the update had
  failed.
- An install that's cut off anyway puts back what it had moved, and Graft
  downloads the update again and installs it at a later quit, instead of
  saying it couldn't replace itself. A hidden copy that an earlier cut-off
  install left in Applications is deleted.
- Opening Graft again within seconds of quitting to install an update no
  longer says the update failed. The banner says Graft is installing until
  the install has finished.
- Starting a build while Graft is quitting to install an update no longer
  cuts the build off. Graft stays open, and the update installs at a later
  quit.

### Fixed

- A dump logs in with only the root password you entered, or the SSH key
  you named. It never tries a default password, or other keys on the Mac.
- A dump that had to leave out app extensions keeps a complete IPA of the
  same version that's already staged, instead of replacing it.
- Remove Graft's Data keeps a folder from before the rename when it holds
  anything Graft still uses, such as your config, a signing certificate or a
  tweak, and lists it under Not removed.
- Graft won't use an IPA or a tweak that contains a link pointing outside
  it. The message names the entry.
- After you delete an app's staged IPA, Update no longer downloads the
  version a device already has and installs it again. With nothing staged,
  Update compares the App Store's version with the one each device was last
  given.
- A dump whose tool prints nothing for 10 minutes now stops on its own,
  frees the device for the next dump and removes its temporary files. When
  the other dump tool can run, Graft tries it next, as after a failed dump;
  otherwise it says what to do: unlock the device and keep it awake, open
  the app on it, then dump again.
- Temporary folders left by a dump that was killed, as when Graft is
  force-quit, are removed when the next dump starts, once they're an hour
  old.
- A Stop that ends Graft's command-line tool as it starts now reads as
  Stopped, not "graft ended with an error: exit 15". Graft reads the status
  of a command a signal ended as Terminal does: 143 for a Stop, 137 for a
  Force Stop.

## 2.4 (2026-11-29)

### Jailbreak dumping

- Dumping from a jailbroken device is now set up and run from the app.
  Settings › Jailbreak has a switch, Dump apps from a jailbroken device, off
  by default, that puts the Decrypt card on each device's page.
- A device that looks jailbroken gets the Decrypt card even with the switch
  off, with Turn on dumping beside it. To tell, Graft only checks whether an
  SSH server answers, when the device connects and when you open its page,
  and never logs in for it.
- The Decrypt card leads with one line: Ready, Ready to try, or what's in the
  way and its fix. With no root password stored, Set root password… is right
  under it. When the device refuses the stored one, the line says to set the
  root password again, with the same button under it.
- Set up… on the card lists what the device still needs: the root password,
  OpenSSH, and frida-server 16.6.6, with commands to copy that download it,
  check its SHA-256 and install it. Graft shows the commands and never runs
  them.
- After a dump, the Decrypt card can show the decrypted IPA in Finder or save
  a copy anywhere (Save IPA…).
- The card no longer has a Backend picker. Graft picks the dump tool, and
  falls back to the other one on its own.
- Graft.app now includes frida-ios-dump and frida 16.6.6, and reaches the
  device's SSH over USB itself, so dumping needs nothing to install on the
  Mac. Homebrew's `iproxy` is no longer used, and the frida-server commands
  reach the device through `graft --usbmux-connect`, not libimobiledevice's
  `inetcat`.
- The source archive now includes frida 16.6.6's source, and the source of
  each LGPL library built into frida's native module.
- Graft never sends an SSH password you didn't enter. With no root password
  stored and no key set, the decrypt check says so, and neither dump tool
  that logs in is started. Earlier versions fell back to the jailbreak's
  stock password.
- The setup Graft is tested with is frida-server 16.6.6 on the device and
  frida-ios-dump on the Mac. On frida-server 17, Graft tries bagbak 5: it
  decrypts the main app, Graft copies the rest of the app over SSH, and the
  extensions are left out. It didn't decrypt on the device we tested, so
  the check calls it unproven rather than ready.
- A dump no longer stops at the Apple Watch placeholder iOS keeps inside an
  installed app with a Watch companion.
- Clearer errors when the device no longer trusts this Mac, is locked, or
  won't open the app (not installed, offloaded, or limited by Screen Time),
  and when bagbak hands back a binary it didn't decrypt.
- When frida-server isn't running on the device, the Decrypt card says so,
  with the fix for a device that restarted (jailbreak it again) and for
  frida-server alone stopping (restart it), in place of frida's own message,
  cut off, and a fix for one jailbreak.
- A dump cut short by the device being unplugged or locked says the
  connection was lost and to reconnect it, in place of the end of
  frida-ios-dump's traceback. Any other crash Graft can't name says
  frida-ios-dump stopped with an error; Verbose shows what it printed.
- A dump works with other iPhones or iPads plugged in: frida-ios-dump now
  dumps the device you picked.
- Without `--device`, the decrypt check and `--set-ssh-password` use the
  device a dump would reach, and a password is never stored under a guess
  when two devices are connected.
- A Stop during a dump removes its temporary files, including the
  decrypted app frida-ios-dump unpacks into the temporary folder. Each
  dump now gets a folder of its own, so a failed one leaves nothing
  there either, and two dumps on different devices no longer share one.

### Changed

- The build bar says "Sends to LiveContainer on iPhone 15 Pro" for a
  LiveContainer app, which you then import in LiveContainer, and "Installs on
  iPhone 15 Pro" for a Sideload app, in place of "Installs to … via …".
- Messages in Settings, Builds and Repos say "Graft" rather than "graft" or
  "the CLI", and the App Store sign-in's warnings no longer name the tools
  behind it.
- When the App Store doesn't answer, an app's Source IPA says "Couldn't check
  the App Store: no internet connection, or the App Store didn't answer", in
  place of the network library's error.
- An app with an update shows an Update chip in the sidebar, in place of a
  bare arrow.
- The first-run screen for a free Apple ID lists the steps on the device as
  two, under "If you haven't already, on your iPhone or iPad:", names
  SideStore, AltStore, iloader and Impactor, and labels its links Open
  SideStore, Open iloader and Open the LiveContainer guide. Return no longer
  answers "Do you have a paid Apple Developer account?".
- The paid setup's review says whether each device connected to the Mac is in
  the provisioning profile, and how to make one that lists it. Settings ›
  Preflight says "iPad Air isn't in this provisioning profile", with where to
  add it, in place of a list of UDIDs.
- Graft says Developer Mode is off before a build stops on it: on the bar
  under the app's header, from its last reading of the device the build goes
  to, and in a Developer Mode row in Settings › Preflight. The device's page
  adds what to do when the switch isn't listed: press Build & Install once,
  and Graft makes it appear.
- Settings › Preflight counts a locked device and Developer Mode off as
  Waiting, with an amber mark, not as Fail: nothing failed, and the row says
  what to do on the device.
- VoiceOver hears a build start, finish and fail, a device connect and
  disconnect, the build bar's destination change, the update banner's news,
  Check for Updates… starting, and Preflight Re-run's result.
- Help › Check for Updates… shows "Checking for Graft updates…" at the bottom
  of the window until it has an answer, where nothing showed for up to a
  minute.
- What's New fits its window to the release notes it shows, from a small
  window up to most of the screen, and grows when you show earlier releases.
  A window left tall by a long release no longer stays tall for a short one.
- A build's notification names the app as the sidebar does, not by its name
  in config.yaml, and the update log names each app that way and each step
  in plain words: "Building", "Installing on iPad Air".
- Settings › App Store says "a sign-in Graft can't read: sign in again" for a
  sign-in another ipatool made, and the sign-in sheet explains it without
  guessing at an older Graft.
- Plainer words across the app: Add App's fields and lookup line, the attach
  tweaks sheet, the App Store row ("you have 5.1", "not downloaded yet"),
  Edit's toggles, each with a tooltip, Build options' Device ("Default
  device"), the build bar's tooltips, the empty Devices section, LiveContainer
  on a device's page, the device's header (its kind, with its model on the
  tooltip), the Intel welcome, the account rows, a free Apple ID's App Store
  Connect card, and a delivery Graft can't compare ("Build & Install again to
  start fresh").
- Offline, an update for a tweak whose repo's index is over a day old no
  longer keeps the app's Update chip from the last check.
  `graft --repo-packages` fetches the index again, and the update sheet says
  the index is out of date when the app has other updates.

### Fixed

- When Graft reaches only one of the App Store and canister.me, an app keeps
  the Update chip the other one gave it at the last check, while a device it
  can go to is connected, and the update sheet says which one Graft couldn't
  check. Earlier versions took the chip down.
- An app's update line no longer makes the window grow to the screen's
  height, with its top cut off, when it names a device that isn't connected
  or says Developer Mode was off.
- A tweak that canister.me answered with something Graft can't use says why:
  `graft --update --plan` gives the reason after "couldn't be checked", and
  the update sheet's row gives it too.
- A device's page says "Not sent to this iPhone yet." (or iPad) for an app
  sent to other devices but not to that one, where it said "Not sent to a
  device yet.", which wasn't true.
- A default device written into config.yaml in lowercase is the default
  everywhere: Devices marks it, no longer lists it a second time as
  unplugged, and keeps its name while it's unplugged.
- When the Mac's disk fills up while a build is being signed, Graft says it's
  out of disk space, as it does elsewhere, instead of showing the signing
  tool's own message.
- A Stop while Graft hands a build to PlayCover waits a moment for the
  handoff to finish, so it no longer leaves a copy of the build in the temp
  folder.
- In Builds, the menu of a build that stopped because Developer Mode was off
  says "Re-install… (not built: needs Developer Mode)" rather than "build
  failed".
- An app's page no longer brings back an earlier build's Turn on Developer
  Mode card after you stop a build, or for a moment as a build or an update
  ends.

## 2.3.3 (2026-11-28)

### Fixed

- Updates install again. From 2.0.2 through 2.3.2, Restart to Update,
  Update and installing on quit each closed Graft without installing the
  update it had downloaded, so it downloaded the same update again at the
  next launch. If you're on one of those versions, download 2.3.3 from
  GitHub Releases once and replace Graft.app; from then on, updates install
  themselves.

## 2.3.2 (2026-11-28)

### Security

- When a tweak fetch or update is stopped hard on a disk without hard links
  (exFAT, a network share), Graft clears the empty file it left in the
  tweaks library once it's 10 minutes old, so a later fetch of that version
  goes through. A Stop during `--fetch` or `--update-tweak` waits until the
  tweak is in place.
- Graft orders a tweak version's builds on Canister by address and checksum,
  so an update you confirmed isn't refused as changed when Canister lists
  them in another order.
- The update confirmation adds "(no checksum)" to a tweak whose source lists
  no checksum, even once you trust it: Graft can't check that download, and
  your yes covers only its address.

### Changed

- Update Apps names the app on every device line: "Photos → iPad mini via
  LiveContainer".
- A device that isn't connected during an update says "Connect it to install
  this update.", in dim text.
- An app not sent to a device yet shows "On device: not yet", with no
  warning dot, and its pane says "Not sent to a device yet."
- A Sideload build signed with a development profile that stops because
  Developer Mode is off ends with a neutral "Turn on Developer Mode" card
  that says where the switch is and to press Build & Install again. The card
  goes once a build or an update of the app starts, and Builds lists that
  build as "Needs Developer Mode", not "Failed".
- Build progress, the build log and Re-install name each step in plain
  words, such as "Adding tweaks…" and "Sending to LiveContainer".
- Settings names the switch "Check for Graft updates automatically", and the
  App Store rows "App Store sign-in" and "Decryption".
- The update sheet says "Can't install yet:" for a device that isn't ready,
  and the update log names each device it installs on.
- More of Graft's messages call it Graft, not "graft" or "the CLI".
- With no apps yet, the main pane says to press + at the top of the sidebar;
  an app with no IPA shows "IPA: none yet"; and the build bar leaves out
  "(no default device is set)" when Graft knows only one device.
- VoiceOver says what the delivery and connected dots mean, reads the LC
  chip as "LiveContainer", and says what the LiveContainer source's Copy
  button copies.
- For agents: `build-end` and `--builds` rows carry `next_step:
  "developer-mode"` for a build refused because Developer Mode is off, and
  the update plan's tweaks carry `checksum` and `lookup_failed`.

### Fixes

- With an app of Apple's own whose tweak only an out-of-date repo index
  lists, an update check where canister.me answered counts as answered, not
  as offline.
- When GitHub stops sending partway through Graft's update check or a Graft
  download, Graft says GitHub didn't answer in time, and once GitHub starts
  answering an update check, Graft waits at most 30 seconds for the rest.
- A damaged `.appstore-versions.json` doesn't stop Get an older version…:
  Graft keeps only what it wrote there.
- Graft refuses a FIFO in place of an attached tweak or a PlayCover settings
  file, without waiting on it.
- A full disk during a tweak update leaves the earlier rollback copy whole.
- Graft says "Your Mac is out of disk space" only when this Mac's disk is
  full, not when another program reports "No space left on device".
- Stop during an update takes effect at once, even when the device
  connection hangs while Graft asks whether a failed build's device is still
  there.
- A Stop just as PlayCover is handed an app leaves PlayCover the copy it's
  about to install, and Graft knows PlayCover has installed it by the app's
  changed Info.plist, whatever the Mac's clock does.
- Graft clears what stopped runs leave behind: half-downloaded tweaks, once
  they've sat an hour, at any update; temporary copies beside config.yaml;
  and, with `--lc-clean --cert-only`, the hidden partial certificate a
  cut-off `--lc-push-cert` left in LiveContainer. Remove Graft's Data lists
  the folder a stopped `--lc-push-cert` leaves.
- Two Graft runs at once keep each other's App Store refusals and PlayCover
  settings.
- An install on another device that landed reads as done even when Graft's
  delivery log won't open.
- A default device whose UDID is written in lowercase in config.yaml is
  still the default.
- A repo index dated in the future counts as out of date.
- Each archived build's name ends with a short random part after its time,
  so two builds of one version in the same second keep separate archives.

## 2.3.1 (2026-11-26)

### Security

- A tweak updates only from where it came from: the repo or Canister
  repository you fetched it from. Another repo that publishes the same
  package can't replace it in your apps.
- When Graft can't verify a tweak update (Graft has no record of where the
  tweak came from, the source doesn't use HTTPS, or it lists no checksum),
  the update confirmation says why and where the update comes from, and the
  tweak updates only if you turn on **Trust this source**. You're trusting
  the update the confirmation shows: if the source offers something else by
  the time it runs, Graft doesn't update that app, and says so. The Tweaks
  pane asks first too.
- Graft names each tweak it downloads (`<package id>_<version>.deb`, with
  its architecture when the package names one), keeps a download only if
  it's a .deb of the package it asked for, and never replaces a different
  tweak. Fetching from a Canister search takes the build from the repository
  the result shows. In Terminal, a fetch by package id that several Canister
  repositories list names them and asks you to pick one.
- A Canister repository recorded as a tweak's source whose address has moved
  counts as unverified.
- A copy of the LiveContainer certificate left in the temporary folder by a
  push that was killed is removed the next time Graft runs.

### Changed

- With a paid account, Add App starts a new app on Sideload, as the setup
  screen and the docs say, then on what you chose last. A line under the
  picker says what each mode does. With a free Apple ID, Add App shows
  Delivery: LiveContainer.

### Fixes

- ⌘Q and Graft › Quit Graft work while a sheet is open: an update's
  progress, Edit…, a confirmation. With work running, Graft asks first, as
  it does with no sheet open, and quitting during an update's install waits
  for it to finish. With nothing running, Graft quits, and an open sheet's
  unsaved changes are discarded.
- What's New shows what's new to you: after an update, the releases since
  the version you used before; from Help › What's New…, the latest release.
  **Show earlier releases** shows the rest, in the same window.
- Check device says which device it checked ("Checked iPad mini — the record
  still stands"), and says so when the delivered file is gone from it.
- In an update's progress, a device whose install Stop Now canceled says
  Stopped, with Try Again. Not started is for devices the update never
  reached.
- Build for this Mac names a tweak it can't build by its name in the Tweaks
  library.
- Hints and messages about a device say iPhone or iPad, and LiveContainer's
  folder in the Files app is On My iPad on an iPad.
- After a get that changes an app's hold, Graft checks just that app for
  updates again.
- `graft --update` in Terminal names the tweak step as the app does: "→
  tweaks: 1 tweak".
- A device that's locked, or asking whether to trust this Mac, says "Unlock
  it and tap Trust" in the sidebar and on the app's bar, and Graft reads it
  again on its own, within a few seconds at first and every half minute
  after.
- Build & Install, Build for this Mac and Export IPA… wait, and say what to
  do, until the app has a decrypted IPA. Build & Install also waits for a
  connected iPhone or iPad, or for Skip install.
- Before the App Store is set up, Get latest from App Store, Get an older
  version… and Update wait and say where to set it up, with Open Settings.
- When a check can't reach the App Store or canister.me, as when your Mac is
  offline, the update marks stay and Graft checks again within the hour.
  Check for updates now says how it went, and VoiceOver reads it.
- After a LiveContainer build, the app's pane says where the IPA went and
  what's left ("Sent to LiveContainer on iPhone 15 Pro. Open LiveContainer
  and import Example to finish.").
- Set Up LiveContainer says what would stop it before you press Set Up: an
  App Store Connect key that isn't set up yet (with Open Settings), or
  Developer Mode, which a LiveContainer from Graft needs on iOS 16 and
  later. It installs one LiveContainer by default, and with a free Apple ID
  and LiveContainer already on the device, lists only Import Certificate.
  With a paid account, when LiveContainer isn't on the device, the bar also
  offers switching the app to Sideload.
- Dump in a device's list of apps waits on a device without a jailbreak, as
  the Decrypt card says. On an Intel Mac, a newer App Store version says to
  drop a newer decrypted IPA on Source IPA, without the update arrow.
- A full disk says "Your Mac is out of disk space: free some and press Try
  Again" wherever it stops a get, a build, an update or a tweak update. An
  expired App Store sign-in says it has expired and points to Sign In
  Again….
- When GitHub is slow to answer Graft's own update check, Graft waits up to
  30 seconds, then says "GitHub didn't answer in time".
- An app held at a build whose file was deleted says so ("held at 1.2 (build
  1 of 2), which isn't downloaded"). A device unplugged mid-update reads as
  waiting in the log too.
- A PlayCover handoff that fails or is stopped removes its copy of the IPA
  from the temporary folder. A damaged PlayCover settings file, a damaged
  `.ipa-info.json` in the cache, or a version with square brackets in it is
  handled without stopping anything.
- Fetching and updating tweaks works on volumes without hard links, such as
  exFAT or a network share.
- Graft's self-update finds its install in the update log even after a
  system tool's message with no line break.
- When Graft can't write its log after the device already has LiveContainer
  or the certificate, Set Up LiveContainer says what wasn't recorded, and
  the install and the reminder carry on.
- On an Apple silicon Mac running Graft-Intel.zip, a newer App Store version
  says to use Graft.zip, or to drop a newer decrypted IPA on Source IPA.
- On an Intel Mac, Settings › App Store says in one line that getting apps
  from the App Store needs a Mac with Apple silicon, and to add apps from a
  decrypted IPA, with no sign-in or setup to do. With Graft-Intel.zip on an
  Apple silicon Mac, it says which download can.
- Terminal: `--trust-tweak <confirm_key>` confirms an unverified tweak
  update for `--update` and `--update-tweak`, and `--fetch-repository ID`
  pins `--fetch` to one Canister repository. The update plan adds
  `checks_failed`, each tweak's `source`, `verified`, `unverified_reason`,
  `confirmed`, `confirm_key` and `trust_changed`, and each app's
  `needs_confirmation`; `tweak-update` adds `confirm_key`.

## 2.3 (2026-11-26)

### New

- **Updates for your apps.** Graft now says when an app has something to update:
  a newer version on the App Store, a newer build of a tweak it uses, or a
  build that changed since it was last installed. The app shows an arrow
  mark in the sidebar, and its pane says what ("Update available: App Store
  1.2.0 · 1 tweak"). Update & Install shows what will change and where it
  installs, then updates the tweaks, gets the App Store version, builds and
  installs, showing its progress as it goes. Update All, when two or more
  apps have an update, does the same for each of them.
- An update installs on every device the app is on: one build, then the same
  build on each. The confirmation lists each device, and the progress shows
  each install with its own result and Try Again. A device that isn't
  connected waits ("iPad mini isn't connected: it'll update when it is")
  while the others install, and its install is offered again once it's
  connected. A device that can't take the build, with Developer Mode off
  say, doesn't stop the others. An update that only waits for a device doesn't mark the app in
  the sidebar, and Stop updating ("Stop updating Example on iPad mini") stops
  waiting for a device you no longer use. Graft never buys or claims an app,
  and never moves an app off a version you're holding it at. When an updated
  tweak is shared, the confirmation names the other apps that use it, and
  Also install … now installs them too. After you re-install an older build
  on a device, the pane offers Install Update for that device instead of
  installing on its own.
- Stop during an update stops at once, except during an install or while a
  tweak is being swapped in, which finish first. Stop Now cancels that
  install, and after three minutes Force Stop ends it. Try Again picks up
  where it stopped. Quitting during an install waits for it to finish.
- **A daily check of your apps.** At launch, once a day while it's open, and
  after a get, build, tweak update or update, Graft checks your apps and
  their tweaks for updates. It sends your apps' bundle IDs to Apple's App
  Store lookup and your tweaks' package IDs to canister.me, and nothing that
  identifies you or your Mac. Settings › Updates › Check my apps for updates
  turns these checks off, and Check for updates now still checks when you
  want.
- **Pick the device for a build.** The app's bar says where the next Build &
  Install goes, and why. Change sends the next Build & Install to another
  connected device, then goes back to the default; a build that fails or is
  stopped before installing keeps the pick for the retry. With the default
  device unplugged, a build goes to the only other device connected, and
  with several connected, the bar asks you to pick one. Settings names a
  default device that isn't connected.
- A build signed with a profile Graft makes, or a LiveContainer install, to
  a device added to your developer account since you saved App Store
  Connect, reads the account's devices again first, so the profile includes
  it. A device that isn't registered is named in the error; Graft never
  registers one.
- **Set Up LiveContainer.** A device's pane sets up LiveContainer in one
  sheet. With a paid account, Set Up checks the device against your
  developer account, installs LiveContainer and puts the certificate on the
  device. The sheet then lists the steps to do on the device: importing the
  certificate, JIT-Less Diagnose, importing your apps, and Convert to Shared
  App. LiveContainer asks for your `.p12`'s password on the device; Graft
  can't type it for you. With a free Apple ID, it links to SideStore and
  iloader instead. While a certificate Graft put on the device is still
  there, the device's pane says so, with Remove it. For a LiveContainer app,
  the bar offers Set Up LiveContainer… when the device it's building for has
  none.
- **Developer Mode.** On iOS 16 and later, an app signed with a development
  profile opens only with Developer Mode on. Graft now checks before it
  builds one. If it's off, the build stops, after making the switch appear
  on the device in Settings › Privacy & Security › Developer Mode, which iOS
  hides until then. The device's page shows whether it's on. In Terminal,
  `--device-info` reports `developer_mode`, and `--list` reports
  `needs_developer_mode`.
- **Holds by build.** When the App Store has two builds of one version,
  getting one holds the app at that build: the pane says "Held at 1.2.0
  (build 1 of 2)", and builds use that build even when the other is staged
  too. Moving between those builds marks the app out of date, and the Cache
  pane marks the file the build uses. Dropping an IPA of the held version,
  or decrypting it from a jailbroken device, holds the app at that version
  by number, with a warning.
- **Updates in Terminal.** `graft --update <app>`, or `--all`, updates the
  app's tweaks, gets the App Store's newer version, then builds once and
  installs on every device the app was installed on. `--plan` says what it
  would do, device by device, and changes nothing. It never buys or claims
  an app or lets go of a hold, and installs only what changed: after you
  re-install an older build, it leaves that install to you. Run it again to
  pick up where a failed or stopped update left off; it installs only where
  the app isn't up to date. A Stop during an install lets the install
  finish, and a second Stop ends it. `graft --drop-update-target <app>
  --device <UDID>` stops updating an app on a device that's gone.
  [AGENTS.md](AGENTS.md) tells an AI agent how to use it.
- **PlayCover keeps your settings.** Graft turns off PlayCover's keymapping
  and PlayChain only on an app's first handoff, and says so. After that it
  keeps what you set in PlayCover: turn keymapping on for a game and it
  stays on when you rebuild. If PlayCover changes either one anyway, Graft
  puts yours back.
- **Graft waits for PlayCover's install.** After handing a build over, Graft
  waits up to two minutes and says "PlayCover installed Example 1.2.0".
  Build for this Mac, and Install to Mac… in Builds and the Cache, show
  "Waiting for PlayCover to install Example…" with Stop, which ends the
  wait, not the install.
- **A tweak that can't run on macOS is refused.** Build for this Mac and
  Install to Mac… refuse a tweak that needs an iOS framework macOS doesn't
  have, naming the tweak and the framework. A framework the app itself links
  only gets a warning. A tweak's own frameworks now get the stand-in
  Preferences framework too, as its libraries already did. The tooltips say
  that not every iPhone or iPad app runs under PlayCover, even without
  tweaks, and how to tell.

### Fixes

- An iPad's page in the sidebar says iPad where it used to say phone.
- Check device on a LiveContainer app's pane looks on the device the app was
  last delivered to. It used to ask whichever device was connected and say
  the record still stood.
- Install to Mac… in Builds says why when the handover fails; it used to say
  nothing.
- Re-install… asks before it installs on a phone. The confirmation names the
  app, the build and the iPhone or iPad it goes to, and says so when that
  device isn't connected. Return re-installs, and Escape cancels.
- Graft no longer installs an update that needs a newer macOS than this Mac
  has. It says which macOS the update needs, offers no Try Again, and
  doesn't download it again at every launch; once the Mac is upgraded, the
  update goes ahead.
- When an update can't install itself, its message names the right
  download: `Graft-Intel.zip` on an Intel Mac, or on an Apple silicon Mac
  with macOS 13.
- The Builds list shows a build as soon as it ends, without relaunching
  Graft.
- A window opened behind another app lists the connected devices right away,
  instead of saying "Looking for devices…" until you switch to it.
- An iPhone or iPad newer than Graft's list of models shows its own name, or
  "iPad" or "iPhone", instead of its long device ID.
- Settings › Preflight shows "not connected" as information when no iPhone
  or iPad is plugged in, not as a failure. A build that installs still
  needs one.
- Edit, Remove, Stop building, Re-install, the Builds list and the build log
  use an app's display name, not its short name.
- The quit question names what's running: exporting an IPA, building an
  app, or building and installing one.
- The build log's header and the Builds list show a local date and time.
- A device's LiveContainer section no longer says it's managed by SideStore
  or AltStore when LiveContainer isn't installed. It says SideStore or
  AltStore is on the device, and to install or update LiveContainer with it.
- A get by version id downloads the build you picked when another build
  shares its version number. It used to take a staged copy of that number,
  which could be the other build.
- Every icon-only button has a VoiceOver name, such as "Update" or "Delete"
  plus the tweak's name. The Tweaks filter's placeholder fits its field.
- A device dump's output opens on its newest line.
- For people building Graft: the release check that the Intel build reads
  `GraftBundleArch` now reads Swift the way a Release build compiles it.

## 2.2.1 (2026-11-25)

### New

- **macOS 13 on Intel Macs.** `Graft-Intel.zip` now runs on macOS 13
  Ventura, as well as macOS 14 and later. It's still a test build.
  `Graft.zip`, for Apple silicon, still needs macOS 14. A Mac with Apple
  silicon on macOS 13 can run `Graft-Intel.zip` too, and its banner says
  `Graft.zip` needs macOS 14 or later. On macOS 13, the up and down arrow keys
  don't move through Add App's search results: click a result, or press
  Return to pick the first.

### Fixes

- Get an older version… tells apart builds the App Store has under the same
  version number. They used to look like the same row twice. Now they read
  "1.2.0 (build 1 of 2)" and "1.2.0 (build 2 of 2)", numbered from the
  oldest, and hovering over one says which it is. Show More renumbers them
  when it finds an older one.
- Graft finds its own Python by name, whatever its version, as its updater
  already does. A later release built on a newer Python would otherwise skip
  the check that the app and its Python come from the same download, Apple
  silicon or Intel.
- For people building Graft: a release build runs the tests of Graft's
  ipatool patch and stops if one fails; each download is built for its own
  oldest macOS and checked against it; and an Intel release no longer passes
  its check when the app names `GraftBundleArch` only in a comment or an
  `#if false` block. The test suites also no longer depend on the Mac they
  run on, and a test build of the app keeps its settings apart from the
  Graft you use.

## 2.2 (2026-11-25)

### New

- **Intel Macs, as a test build.** `Graft-Intel.zip`, beside `Graft.zip` on
  the release page, runs on an Intel Mac with macOS 14 or later. It stays a
  test build until it has run on a real Intel Mac. Everything works except
  what needs Apple silicon: App Store sign-in, getting and decrypting App
  Store apps (older versions and free ones included), and Build for this Mac
  with PlayCover. Those buttons are still there, disabled, with "Needs a Mac
  with Apple silicon". On an Intel Mac, use a decrypted IPA you already have,
  or dump one from a jailbroken device. App Store search still works, for
  adding an app by name, and needs no sign-in.
- Each download updates itself from its own zip, and checks that the update
  is the same build before installing it. If a release doesn't have your
  build's zip yet, Graft says there's no update for this Mac yet.
- `Graft.zip` opened on an Intel Mac says to download `Graft-Intel.zip`, with
  a button to the releases page. `Graft-Intel.zip` opened on an Apple silicon
  Mac runs, with a banner saying to download `Graft.zip` for everything.
- Help › Join the Graft Discord, the same button in Settings › Version, and a
  link in Graft › About Graft open the Graft Discord, for questions and help.

### Fixes

- Get an older version… stops when the connection stalls. It used to wait
  about a minute on the version it was reading, mark that version as
  unavailable, and go on to the next one, up to a minute each. Now the list
  stops there and says reading that version timed out. The versions it had
  read are kept, so Try Again picks up where it stopped. If that version
  times out again, it's marked as unavailable and the list goes on.
- Get an older version… copes better with slow connections: a request for a
  version's details now fails only after 30 seconds with nothing arriving,
  not after 30 seconds in all.
- Export IPA… no longer freezes the window when it saves to a drive where
  it has to copy the file into place, such as some network and FAT drives.
  The window stays responsive while the file is copied, and Stop ends the
  copy and leaves nothing in the folder. If a file with the same name
  appears in the folder while the file is copied, Graft leaves it alone and
  says so.
- When an export fails, the error names the file you chose, not the
  temporary folder Graft built it in.

## 2.1 (2026-11-24)

### New

- **Get an older version.** When a new version of an app breaks a tweak, Get
  an older version… on the app's pane lists the versions the App Store still
  has for your Apple ID, newest first, with their dates, and gets the one you
  pick. Graft then holds the app at that version: builds use it, and the pane
  says "Held at 1.2.0 · newest 1.4.0" instead of "update available", until you
  press Get latest from App Store. Only apps your Apple ID has, Apple doesn't
  serve every old version, and some apps refuse to run once they're too old.
  In Terminal: `graft --appstore-versions --app <name>`, then
  `graft --appstore-get --app <name> --version-id <id>`.
- A preferred version set in Edit App is now a hold too: the pane says "Held
  at", not "update available", and Get latest from App Store sets it back to
  latest.
- If PlayCover isn't installed, Build options on an app's pane now says so
  above Build for this Mac, with a Get PlayCover button that opens
  PlayCover's releases page on GitHub. Graft doesn't download or install
  PlayCover. When handing a build to PlayCover fails because it isn't
  installed, the error names that page too.
- **Export IPA…** in Build options saves the app's IPA with its tweaks
  injected, unsigned, where you choose, for an on-device signer or TrollStore
  on your own devices. Nothing is signed or sent to a device, whatever the
  app's delivery mode, and the export doesn't appear in Builds. In Terminal:
  `graft example --export-ipa <file>.ipa`, which checks it can write there
  before it builds. Under `--json`, a failed export's `build-end` says why in
  `reason`, such as `exists` or `unwritable`.

- Help › Star Graft on GitHub and Help › Support Graft on Ko-fi open those
  pages in your browser. The same two buttons are in Settings › Version, and
  Graft › About Graft links them too.

### Fixes

- Help › Check for Updates… no longer offers Update for an update Graft is
  already downloading. It used to, and still said the update was available
  after the banner said it was ready. Now it says the download has started
  and the banner shows how it's going. For an update that's ready it offers
  Restart to Update, as the banner does, and after a failed try it says why,
  and offers Try Again when trying again can help.
- If you put an older Graft back after an update installed, Graft no longer
  says it couldn't update, as long as the copy you put back is 2.1 or later.
  It now checks the update log before it says an update failed. The log's
  times now include their offset from UTC.

## 2.0.2 (2026-11-24)

Graft now updates itself.

- **Automatic updates.** When a newer Graft is out, Graft downloads it from
  GitHub in the background, checks it, and shows Restart to Update in the
  banner at the bottom of the window. If you don't restart, it installs the
  update when you quit. The old Graft.app goes to the Trash, so you can put it
  back.
- **Checked before it's installed.** The download must match the SHA-256
  GitHub lists for it, and the app inside must be Graft, newer than yours,
  signed with the same developer's Developer ID as yours and notarized by
  Apple. If any check fails, Graft deletes the download and the banner links
  to the release page.
- **Never in the middle of work.** Graft doesn't install an update while it's
  building, installing or downloading an app. It waits until that's done, or
  until you quit.
- **Settings › Updates** has a second switch, Download and install updates
  automatically, on by default. With it off, the banner offers Update, which
  downloads, checks and restarts when you choose it. The first switch is now
  called Check for updates automatically.
- **When it can't.** Graft can't replace itself when it runs straight from
  Downloads, or from a folder your account can't change. The banner says so
  and links to the release page. If an install fails after Graft quits, Graft
  keeps the version you have, says so the next time it opens, and writes what
  happened to `~/Library/Logs/Graft/update.log`.
- `graft --download-update` downloads and checks a newer Graft from Terminal.
  [What Graft connects to](docs/network.md) lists the download.
- **Remove Graft's Data.** Help › Remove Graft's Data… lists everything Graft
  keeps outside Graft.app, each with its size and what it is: its folders,
  your App Store sign-in, ipatool's App Store components, the decryption
  model, your `.p12` and SSH passwords, the `graft` link for Terminal, the
  app's own settings, the update log, and temporary files a stopped run left
  behind. Check what to remove, and it removes that and nothing else. Your
  passwords stay unless you check them, and anything `config.yaml` points to
  outside Graft's folders is never removed. It waits while Graft is building
  or downloading, and when it's done it says what it removed, so you can quit
  Graft and move it to the Trash. In Terminal, `graft --remove-data` lists
  the same, and `--items` removes what you name.
  [Removing Graft](README.md#removing-graft) has the whole list.

### Fixes

- **If Apple stops serving the macOS restore image** that the bundled ipatool
  takes the App Store's frameworks from, the first sign-in or App Store action
  on a Mac now says so in plain words: a newer Graft fixes it, and the update
  notice (or Help › Check for Updates…) says when one is out. It used to show
  only ipatool's own error, such as "server returned 403 Forbidden". A Mac
  that already has those frameworks in `~/Library/Caches/ipatool` isn't
  affected.
- Get (free) no longer adds an app to an Apple ID the question didn't name. If
  you signed in as someone else in Terminal while "Get … for free?" was open,
  the app went into that Apple ID's purchases. Graft now checks again as it
  gets the app, and if the Apple ID changed it says so and buys nothing. The
  question also no longer opens by itself when you come back to an app you
  left while Graft was checking.
- If you've made a keychain other than login your default in Keychain Access,
  Graft no longer reads only the login keychain to tell whether it's locked.
  With that default keychain locked, the App Store sign-in could ask for its
  password.
- Check again, in Settings and on the setup screen, and Preflight's Re-run say
  when Graft asked your shell less than 10 seconds before and used that answer,
  instead of looking as if they had asked again. Setting the Mac's clock back
  no longer holds them off.
- A login shell from Homebrew no longer costs Graft your shell's settings the
  first time it runs. macOS checks a new program before it starts it, which
  can take seconds on a slow network, and that time counted against the five
  seconds Graft gives your shell.
- A push into LiveContainer that the phone stopped answering, or that you
  stopped, just as the old copy was moved aside no longer leaves the app
  missing from LiveContainer's Documents. The old copy is put back.
- A phone that goes silent while Graft connects to it, lists its apps, or reads
  or writes LiveContainer's files is given up on after a minute, instead of
  waiting until you press Stop.
- An app that uses its developer's iCloud container now gets the "will probably
  crash at launch" warning when your profile has iCloud but not that
  container.
- A `.p12`, profile or App Store Connect key your user can't read (one copied
  with sudo belongs to root) gets a hint about its owner and permissions, not
  the Privacy & Security one. That hint now names Terminal too, for `graft`
  run there.
- A paid account setup that failed, then was stopped while it put things back,
  still says why it failed.
- A pipx `graft` whose `appstore.ipatool` names Graft.app's own ipatool no
  longer deletes Graft.app's App Store sign-in when it signs in. Neither does
  Graft.app when the setting spells that path another way: in another case,
  through a hard link, or under /System/Volumes/Data.
- When macOS's Keychain refuses a pipx `graft`'s own ipatool, the hint says to
  sign in again with it in Terminal. It sent you to Graft.app, whose sign-in
  doesn't help that ipatool.
- **Set Up Decryption's check for the App Store state** passes over a folder
  that is a link, and Cancel and the time limit stop it like the rest of the
  step. Another user of this Mac could put a link in place of that state's
  folder in the Mac's Shared folder, to a network folder that is slow to
  answer, and the check, which runs as root, could keep waiting on it past
  Cancel and the time limit. It never read or changed anything there.
- Release Page on the update banner, and Open Release Page after Help › Check
  for Updates…, now open only Graft's own page for the version on offer.
  Graft keeps the last update check's answer between launches, and another
  program on your Mac could change it so the button opened a page somewhere
  else. Graft now builds the link from the version number, and drops a saved
  answer whose version isn't one. `graft --check-update` also names only that
  release's page, or Graft's latest release.
- Quit Anyway no longer leaves a stopped command running after Graft has
  gone. Graft gives a stopped command 10 seconds to clean up before it ends
  it outright, but Quit Anyway waited only 5, so a slow one, and the tools it
  had started, could run on without Graft. Quit Anyway now waits up to 13
  seconds, and Graft still quits as soon as the work has stopped.
- Quitting while Graft sets up your signing account or removes its data now
  says Graft can't stop that partway and will quit when it finishes, and Quit
  Anyway does just that. It used to say Quit Anyway would stop it, then quit
  after 5 seconds and leave it running. Quitting while Graft checks your
  signing files stops the check, as Cancel does.

## 2.0.1 (2026-11-24)

Graft now tells you when a new version is out, and has a new icon.

- **Update notice.** Once a day while it's open, Graft asks GitHub whether a
  newer version is out, through its own CLI (`graft --check-update`), and shows
  a banner if there is one. That's one request, sent as `User-Agent: Graft`,
  with nothing that identifies you or your Mac, and it never downloads or
  installs anything. Help › Check for Updates… asks any time, and Settings ›
  Updates turns the daily check off. [What Graft connects to](docs/network.md)
  lists it.
- **What's New.** Help › What's New… shows this changelog inside the app.
- **A new icon:** two pieces joined on the diagonal and taped, with a leaf at
  the tip.
- **Get Again.** When the version the App Store has is the one already staged,
  Get latest from App Store downloads nothing and says "Already have
  <version>". Get Again, or `--again` with `--appstore-get`, downloads it
  anyway.

### Fixes

- **Set Up Decryption** suggests opening the app you picked first, with a
  button that does it: macOS sometimes clears the App Store state that step
  reads, even for an app you've already opened, and opening the app writes it
  again. If the state still isn't there, root stops before it copies or
  changes anything (the script exits 69) and the sheet says which app to open.
  The time limit root works under no longer measures an app through a link.
- **Quitting, logging out or restarting while Graft is working** (a build or
  install, an App Store download, setting up decryption or your signing
  account, a LiveContainer change, or a decrypt from a device) asks first. Keep
  Working cancels the quit; Quit Anyway stops the work cleanly, then quits.
- **Installing LiveContainer** waits up to 15 minutes for you to close
  LiveContainer only when it's updating a copy already on the device. A first
  install keeps the usual minute and the dropped-connection hint.

## 2.0 (2026-11-23)

Graft no longer needs Terminal.

- **Download it, open it, set it up in the app.** Graft.app carries its own
  `graft` CLI, with its own Python, and every tool it uses: cyan, zsign, ldid,
  ipatool, UnfairPlay and the rest. There's no Homebrew, pipx, Python, Go,
  Xcode or libimobiledevice to install, except libimobiledevice for
  decrypting on a jailbroken device.
- **Sign in to the App Store in the app.** Settings › App Store › Sign In…
  takes your Apple ID, your password and, if Apple asks for one, the code it
  sends to your devices. They go only to Apple, through the ipatool inside
  Graft.app, and Graft saves none of them.
- **Get (free).** When your Apple ID doesn't have an app yet and it's free, Get
  latest from App Store in the app's Source IPA section becomes Get (free). It
  asks first, then adds the app to your purchases at no cost and downloads it. A paid app shows Open in App Store instead; Graft
  never buys anything.
- **Setup, decryption and account changes happen in the app.**
  - The first run asks whether you have a paid Apple Developer account. With
    one, you choose your `.p12` and profile and see the team and devices before
    Graft sets anything up.
  - Settings › App Store › Set Up Decryption… enrolls this Mac for App Store
    decryption, behind macOS's administrator prompt. Graft explains the step
    first and never sees the password. Set Up Again… redoes it after you change
    Apple ID.
  - Settings switches between a free Apple ID and a paid account, and replaces
    a paid account's certificate and profile when they expire, keeping your
    apps, repos and settings.
- **App Store search.** Add App opens on Search: type an app's name, pick it,
  and add it. No URL to paste, and no Apple ID needed to search.
- **macOS 14 or later.** Graft.app now opens on macOS 14 Sonoma as well as
  later versions. Graft 2.0 needs a Mac with Apple silicon. Graft 1.1 may work
  on an Intel Mac running macOS 15 or later, but it was never tested there.
  Graft 1.1 needs macOS 15;
  [Going back to 1.1](docs/upgrading.md#going-back-to-11) installs its CLI
  with `@v1.1`.

### Also in 2.0

- Settings › Command-line tool › Install graft for Terminal links the app's own
  `graft` into `~/.local/bin`, so the command updates with the app.
- Each app remembers the App Store it came from, and is checked for updates,
  its icon and its price there. Add App's Search has a Store picker, and Edit
  App can change an app's store.
- The App Store Connect key is set in Settings, and "Create the provisioning
  profile automatically" is in each app's Edit sheet.
- Builds has "Clean up old builds…", which applies your archive setting now.
- A decrypt UnfairPlay can't verify offers "Use it anyway…", which says what
  that risks first.
- Builds for this Mac under PlayCover no longer need Xcode: Graft.app carries
  the stand-in framework some tweaks need.
- Before zsign signs an app, Graft warns when its profile can't grant what the
  app asks for (App Groups, iCloud, push and the like), and says which are
  likely to crash it.
- A phone that has never trusted this Mac is told to tap Trust, and Graft
  waits a minute for it, instead of failing.
- Settings shows the version of the app and of the CLI it runs. Help › Licenses
  lists every bundled component, and each release page carries the source
  archive.

### Fixes

- Re-saving a password no longer asks for your keychain password. In 1.1,
  storing a `.p12` or SSH password over one already there asked for your login
  keychain password, and replaced it even when you canceled.
- The three known issues in 1.1 are fixed:
  - renaming an app's bundle id removes its Apple Watch app, which can't
    follow it, so the install no longer fails;
  - builds with a paid account no longer print a "PKCS#12 … BER" warning;
  - cyan's color codes no longer show in the build log.
- A Stop during a sideload install ends promptly, and removes the IPA it
  staged on the phone.
- A phone that goes silent during an upload or an install is given up on after
  a minute, with a plain message, instead of hanging. A pulled cable gets a
  plain message too. Installing LiveContainer itself (`--lc-install`) is the
  exception: once Graft has asked you to close LiveContainer on the device, it
  waits up to 15 minutes for that.
- A push into LiveContainer lands whole or not at all. A cut-off push leaves
  nothing under the app's name, and the next push or Clean up removes what it
  left.
- Automatic provisioning puts every enabled iPhone and iPad in the profile,
  not the first three. A cached profile is reused only if it lists your current
  certificate and team, and Graft checks the key's team before it changes
  anything at Apple.
- Setting an App Store Connect key no longer rewrites the rest of the
  `app_store_connect:` section.
- An archive left by a failed install no longer takes a keep slot from a build
  you can re-install, and a clean-up never moves an archive a build is about to
  deliver.
- A failed paid setup, or a failed certificate replace, puts every file and
  password back as it was.
- A locked or unanswering login keychain gives a plain message after a minute,
  instead of hanging.
- The decryption check reads every binary itself, fat64 ones included, and
  never counts one it can't read as decrypted.
- App Store links with no app name in them, `geo.itunes.apple.com` links and
  `itms-apps://` links are accepted, and older `itunes.apple.com/gb/...` links
  keep their store.
- Warnings from saving an app's options or an App Store Connect key show in the
  app instead of being lost.

### Changed

- Graft.app always runs the CLI inside it, never a `graft` installed with pipx.
  The pipx install still works on its own, with the tools you install.
- In config.yaml, an `appstore.ipatool` or `appstore.unfairplay` equal to 1.x's
  default counts as not set, so Graft.app's own copy runs, and so does one
  that isn't there any more, with a note in `--appstore-status`. A relative
  path there, or in `appstore.unfairplay_models`, is now ignored with a
  warning and read as not set. 1.x resolved it against the folder the CLI
  started in.
- An app with no store is looked up in the store of this Mac's region, then in
  the US store. 1.x asked only the US store.
- Signing in to the App Store in Graft replaces a sign-in your own ipatool made
  under 1.x. Your own ipatool then needs to sign in again if you use it in
  Terminal.
- The CLI no longer installs frida. Decrypting on a jailbroken device uses
  frida-ios-dump's own.
- The Graft.app download is an aggregate of separate programs, each under its
  own license. The CLI inside it is distributed under GPL-3.0-or-later, and
  Graft's own source code stays MIT.

Coming from 1.x: [Upgrading from Graft 1.x](docs/upgrading.md) covers your
config, your pipx `graft`, the Homebrew tools you no longer need, your App
Store sign-in, and going back to 1.1. Staying on 1.1? Pin its CLI to `@v1.1`
before any `pipx upgrade` or `pipx reinstall`, or they bring in 2.0's: see
[Going back to 1.1](docs/upgrading.md#going-back-to-11).

The first App Store action on a Mac (usually the first sign-in) downloads
ipatool's App Store components (about 320 MB, skipped if a 1.x ipatool
already downloaded them) from Apple and its Unicorn emulator from PyPI, and
can take several minutes. [What Graft connects to](docs/network.md) lists every host.

## 1.1 (2026-11-18)

Graft works with a free Apple ID.

- With a free Apple ID, Graft builds the tweaked IPA unsigned and pushes it
  into LiveContainer, which signs it when you import it. You need
  LiveContainer on the device, installed with SideStore, AltStore, iloader or
  Impactor. `graft --init` asks which kind of account you have, and switching
  to a paid account later keeps your apps, repos and settings.
- The Mac app's setup screen lists every missing tool with its install
  command, and missing tools show as a notice instead of a failed build.
- Finding your iPhone or iPad no longer needs libimobiledevice.
- An app can be pinned to one LiveContainer when the device has several.
- `graft --lc-clean` removes only files Graft pushed, and Graft won't overwrite
  a file in LiveContainer's Documents unless it knows the file is its own.
- `--dry-run` previews only a build and `--prune-builds`. Any other command
  refuses it instead of running for real.
- A stopped build shows as Stopped, adds nothing to Builds and leaves no
  temporary files behind.
- Your Apple ID data is removed from every IPA Graft builds or installs.
- Your `.p12` and SSH passwords no longer show in process listings, and
  Graft's folders and files are readable only by your user account.
- The Mac app picks up changes made in Terminal when you come back to its
  window, and says so when `config.yaml` can't be read.
- A locked phone is asked to unlock, instead of reporting "no LiveContainer
  found".
- The app works with csh and tcsh, or a shell that forces color, and no longer
  hangs on a slow shell startup file.
- For scripts, `--json` output is pure JSON for every command, and
  LiveContainer errors have their own exit code, 21.

Known issues, fixed in 2.0: a renamed bundle id failed on apps with an Apple
Watch app; paid builds printed a "PKCS#12 … BER" warning; some cyan lines
showed raw color codes in the app's build log.

On 2026-11-19 the 1.1 download was rebuilt without the build machine's file
paths and code-coverage data. Same version, no other changes.

## 1.0 (2026-11-17)

The first public release: the `graft` CLI, installed with pipx, and Graft.app,
which runs it. A paid Apple Developer account was required.

- Injects `.deb` and `.dylib` tweaks into a decrypted IPA with cyan, and
  delivers it into LiveContainer, keeping its bundle id, or signs it with
  zsign and installs it as a normal app.
- Gets the source IPA three ways: an IPA you have, a dump from your own
  jailbroken device (frida-ios-dump or bagbak), or the App Store with your
  Apple ID, through ipatool and UnfairPlay.
- Finds tweaks on canister.me and in APT repositories, and checks them for
  updates.
- Keeps a build history, archived builds per app version for rollback, and a
  delivery state that says when a device is behind your config.
- Installs, updates and signs LiveContainer itself, including side-by-side
  instances, and makes per-app profiles through App Store Connect.
- Runs builds on this Mac under PlayCover.
- Needed macOS 15 or later, Python 3.11 or later, and tools from Homebrew and
  the Xcode Command Line Tools.
