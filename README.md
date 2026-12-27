# Graft

Graft: inject tweaks and install IPAs, into LiveContainer with a free Apple ID
or signed with your paid Apple Developer account. An IPA signer for iPhone and
iPad, as a native Mac app, with a CLI for Terminal.

Graft takes a decrypted IPA, injects `.deb` or `.dylib` tweaks into it, and
delivers the result to your iPhone or iPad over USB or Wi-Fi.

- Delivers into [LiveContainer](https://github.com/LiveContainer/LiveContainer),
  so an app keeps its original bundle ID, or signs and installs it as a
  standalone app with your own certificate and provisioning profile.
- Searches the App Store and downloads apps your Apple ID owns or can get for
  free, then decrypts them on this Mac, including an older version when a new
  one breaks a tweak. It also takes an IPA you already have, or a dump from
  your own jailbroken device.
- Saves the decrypted IPA Graft holds for an app, for your own use: Save
  IPA… on the app's page.
- Exports the tweaked IPA instead, unsigned, fakesigned, or with entitlements
  you add (its main binary signed ad hoc), for an on-device signer or
  TrollStore on your own devices.
- Finds tweaks on canister.me and in APT repositories, and checks them for
  updates.
- Checks your apps and their tweaks for updates once a day, and brings an app
  up to date: the newer App Store version, newer tweaks, one
  build, installed on each device it's on.
- Keeps a build history and archived builds for rollback, and tells you when
  a device is behind your config.
- Installs, updates and signs LiveContainer itself, including side-by-side
  instances.

Everything happens in the app. There's nothing to install in Terminal.

![Graft.app](docs/screenshot.png)

If Graft helps you, a [star on GitHub](https://github.com/GreenglassT/Graft)
helps others find it.

## Install

1. Download `Graft.zip` from [GitHub Releases](https://github.com/GreenglassT/Graft/releases).
   On an Intel Mac, download `Graft-Intel.zip` instead (a test build; see
   [Requirements](#requirements)).
2. Unzip it, move `Graft.app` to `/Applications`, and open it.

Graft.app carries everything it needs:
- the `graft` CLI, with its own Python;
- cyan, zsign, ldid, ipatool, UnfairPlay and the other helpers;
- frida-ios-dump and frida 16.6.6, for dumping from a jailbroken device.

You don't need Homebrew, pipx, Python, Go, Xcode or libimobiledevice.
There's nothing to install on the Mac, for dumping from a jailbroken device
too (see [Decrypt on a jailbroken device](#decrypt-on-a-jailbroken-device)).

## Requirements

- **A Mac with macOS 14 or later,** or macOS 13 or later for the Intel
  download. On a Mac with Apple silicon, download `Graft.zip`, which has
  every feature.
- **On an Intel Mac,** download `Graft-Intel.zip`, which also runs on
  macOS 13. It's a test build until it has run on a real Intel Mac.
  It works from a decrypted IPA you already have, and leaves out what needs
  Apple silicon:
  - App Store sign-in, and getting and decrypting App Store apps, older
    versions and free ones included (search still works, for adding an app
    by name, and needs no sign-in);
  - Set up decryption…;
  - Build for this Mac, and handing builds to PlayCover.

  Those buttons are there but disabled, with "Needs a Mac with Apple
  silicon", and Settings › App Store says so in one line, with no sign-in or
  setup to do. Use a decrypted IPA you already have, or dump one from a
  jailbroken device. `Graft.zip` opened on an Intel Mac only says to download
  `Graft-Intel.zip`; `Graft-Intel.zip` on an Apple silicon Mac runs, with a
  banner saying to download `Graft.zip` for all features.
- **An iPhone or iPad** paired with this Mac, connected by USB, or on the
  same network with Wi-Fi sync turned on. An **Apple TV** paired over Wi-Fi
  takes tvOS apps built from a decrypted IPA, with a paid membership or with
  a free Apple ID through your own Xcode (see
  [Apple TV](docs/wiki/apple-tv.md)).
- **An Apple account,** of one of two kinds. The first run asks which you
  have, and Settings switches later.
  - A **free Apple ID**, with LiveContainer on the device. Graft builds
    unsigned IPAs and delivers them to LiveContainer, which signs them when
    you import them. Graft signs nothing itself on this account, except an
    Apple TV app, which it signs with the certificate your own Xcode makes
    (see [Apple TV with a free Apple ID](docs/wiki/apple-tv.md#apple-tv-with-a-free-apple-id)).
  - A **paid Apple Developer account**, with a development
    certificate exported as a `.p12` and a provisioning profile (a wildcard
    profile is simplest) that includes your device.

### What each feature needs

| To | You need |
|---|---|
| Build and deliver to LiveContainer | LiveContainer on the device. With a free Apple ID, install it with SideStore, AltStore, iloader or Impactor, which also refresh it every 7 days. |
| Install an app as a standalone app (Sideload) | A paid membership, its `.p12` and a profile that includes the device. |
| Install on an Apple TV | A paid membership, its `.p12` and a tvOS profile that includes the TV. Or a free Apple ID in Xcode 26 or later, with the TV paired in Xcode (see [Apple TV with a free Apple ID](docs/wiki/apple-tv.md#apple-tv-with-a-free-apple-id)). |
| Install or update LiveContainer from Graft | A paid membership and an App Store Connect API key, set up in Settings › Account and signing. |
| Make each app's provisioning profile automatically | A paid membership and an App Store Connect API key, set up in Settings › Account and signing. |
| Search the App Store | Nothing. No Apple ID is involved. |
| Download from the App Store | A Mac with Apple silicon, and an Apple ID signed in in Graft. Any Apple ID works, free or paid; it's separate from the account above. The app must be one that Apple ID owns, or a free one Graft can get for it. |
| Decrypt App Store downloads | A Mac with Apple silicon, and an iPhone or iPad app installed on it from the Mac App Store, with the same Apple ID, and opened once. Any free one will do. |
| Dump from a jailbroken device | A jailbroken iPhone or iPad with OpenSSH and frida-server 16, connected by USB. Nothing to install on this Mac (see [Decrypt on a jailbroken device](#decrypt-on-a-jailbroken-device)). |
| Run a build on this Mac | A Mac with Apple silicon, and [PlayCover](https://github.com/PlayCover/PlayCover/releases), a free app you install yourself. Graft doesn't include it. |

## Getting started

### 1. Set up your Apple account

The first time it opens, Graft asks for your Apple account type: **Free
Apple ID** or **Paid Apple Developer account**.

**Free Apple ID.** That's all on the Mac. Graft lists the steps to do on the
iPhone or iPad, if not already done:

1. Install LiveContainer with [SideStore](https://sidestore.io) or
   [iloader](https://github.com/nab138/iloader), using your free Apple ID.
   They refresh it every 7 days. LiveContainer's
   [guide](https://livecontainer.github.io/docs/installation/lc_sidestore) has
   the LiveContainer+SideStore build, which uses one app slot for both.
2. In LiveContainer: Settings › Import Certificate from SideStore. iloader
   doesn't do this step. On iOS 26 and later, apps won't open until the
   certificate is imported: each one fails its first launch with "JITLess mode
   is required since iOS 26".

Graft finds LiveContainer on the device by its bundle ID, so there is no team
ID to set up.

**Yes.** Choose your `.p12`, type its password (leave it empty if you set
none), and choose your provisioning profile. Graft shows the team and the
devices the profile covers before it sets anything up. A connected iPhone or
iPad the profile doesn't list gets **Copy UDID** and **Open
developer.apple.com** under its line, for registering it there and making a
profile that lists it (Graft never registers devices). It keeps the password
in your login keychain, never in a file, and copies both files into its config
folder.

**Later.** The Account row in Settings switches between the two, with **Add
a paid account…** or **Switch to a free Apple ID…**, and keeps your apps,
repos and settings either way. With a paid account, **Replace certificate
and profile…** swaps in a new pair when the old one expires, which happens
every year.

### 2. Add an app

Press **+** at the top of the sidebar, or choose File › New App… (⌘N). Add App
opens on **Search**: type an app's name, pick it from the results, choose its
delivery, and press **Add**. You can also paste its App Store URL, or fill in a
name and bundle ID by hand. See [Adding an app](#adding-an-app).

### 3. Give it a decrypted IPA

A build needs a decrypted IPA of the app. There are three ways to get one:

- **From the App Store.** Once you've signed in and set up decryption (see
  [App Store downloads](#app-store-downloads)), the app's IPA section
  has **Get latest from App Store**. Graft downloads the app, decrypts it on
  this Mac, and stages it.
- **An IPA you already have.** Drop it on the app's IPA section, or
  use **Choose IPA…** there.
- **A dump from your own jailbroken device**, with **Dump an app** on the
  device's page. See
  [Decrypt on a jailbroken device](#decrypt-on-a-jailbroken-device).

These are for **personal use**: your own Apple ID, apps you own or get for
free, on your own devices. Don't redistribute decrypted or modified IPAs.

### 4. Attach tweaks

Find tweaks under **Canister** or in your **Repos**, download them into
**Tweaks**, then click **Attach…** beside Tweaks on the app's page. A `.deb`
or `.dylib` you already have goes in with **Add tweak file…** in Tweaks. See
[Tweaks](#tweaks).

### 5. Build and install

Click **Build & Install**, at the top of the app's page, or press ⌘B.
The App menu has it too, with Edit App… (⌘E) and Update… for the app whose
page is showing.
- **LiveContainer delivery:** Graft delivers the IPA to LiveContainer's
  Documents folder. Open LiveContainer on the device and import it from there.
  That's when LiveContainer signs it and the tweaks start loading.
- **Sideload delivery (paid only):** Graft signs the IPA with your
  certificate and installs it as a standalone app.

Build & Install waits until the app has a decrypted IPA and an iPhone or iPad
is connected, and the build card says which. With no IPA, its status line
says "Needs an IPA: drop one below or use Get latest from App Store." When
the App Store's row shows Get (free), the line names that ("…or use Get
(free)."), and when it shows Open in App Store, the line names only the drop.
Get latest from App Store or Get (free), whichever the row shows, is then the
filled button. When the row shows Open in App Store, or the page has no App
Store (an Apple TV app's), nothing is filled. With no device, the device line
says so. While another app builds, an update runs, an IPA is being added or the
app is open with JIT, Build & Install waits too, and the status line says why,
with the status it stands in for as its tooltip. Build for this Mac and Export
IPA… wait for the IPA too. **Build without installing**, a link at the
bottom of the app's build card, runs one build without a device. **Skip install**, in Build options
(the ⌄ beside Build & Install), does the same for every build of the app
until it's turned off.

Builds lists every build, with its log and archive. See [Building](#building).

## App Store downloads

Graft downloads the App Store's IPA with ipatool and decrypts it with
UnfairPlay, both inside Graft.app. It only downloads apps your Apple ID
already owns, or free ones it gets for that Apple ID; a paid app is bought in
the App Store, never by Graft. Everything happens on your own Mac, for your
own devices.

Two one-time steps, both in Settings › App Store. Settings is the last item
in the sidebar, under Activity. It's a page in Graft's window, not a window
of its own, and Graft › Settings… (⌘,) opens it too.

### Sign in

Click **Sign in…**, type your Apple ID (email or phone) and password, then
the 6-digit code if Apple asks for one (it doesn't always).

- Graft types them into the bundled ipatool's own prompts. They go only to
  Apple, through that ipatool. Graft never saves them, and never puts them on
  a command line, in the environment or in a log.
- ipatool, which comes with Graft, keeps your sign-in, including your
  password, in your login keychain, as it does when you use it on its own.
- The first App Store action on a Mac (usually the first sign-in) downloads
  ipatool's App Store components (about 320 MB) and its Unicorn emulator, and
  can take several minutes. Later ones take under a minute. See [What Graft downloads, and when](#what-graft-downloads-and-when).
- If you signed in with your own ipatool, the sheet says so first: "This signs
  out any ipatool installed separately. That ipatool needs to sign in again in
  Terminal."

While you're signed in, **Sign in again…** sits beside **Sign out**. Use it
when Apple has ended the session: a get then says so, and names the button.
**Sign out** signs ipatool out.

### Set up decryption

1. Install any free iPhone or iPad app from the Mac App Store (only an Apple
   silicon Mac can), signed in there with **the same Apple ID** you use in
   Graft, and open it once.
2. Click **Set up decryption…**, beside Decrypt downloads. In the sheet,
   choose that app (the first one is already chosen) and click **Set up
   decryption…** again. Graft then explains what will happen. Open the app
   once first (the sheet's **Open** button does it): macOS sometimes clears
   the App Store state UnfairPlay reads, and opening the app writes it again.
   Then click **Continue**.
3. macOS's dialog usually names Graft and asks you to allow it administrator
   access ("Allow administrator access for “Graft”?"). On a Mac with Touch ID
   it offers Touch ID or **Use Password…**; on one without, it asks for your
   password. If Graft has to start this step through osascript instead, the
   dialog names osascript. **Cancel** stops here. Graft never sees the
   password.

If your macOS account isn't an administrator, macOS's dialog asks for an
administrator's name and password instead, so someone who administers this
Mac has to type them. The rest is the same: Graft never sees them, and the
decryption model it sets up is yours.

What happens:
- Before root copies anything, it checks that this Mac's App Store state
  (`SC Info.sidb`) is there. If it isn't, the step stops at once, nothing is
  changed, and Graft says which app to open.
- Graft explains the step before macOS's dialog appears, and shows the exact
  command under "The exact command, run as root".
- Root works only in a folder of its own, on its own copy of the app, and runs
  its own copy of UnfairPlay. In a Graft.app signed with a developer team, as
  releases are, root checks that copy against Graft.app's team before it runs
  it, and when Graft.app is signed with Developer ID, the copy must be too. A
  copy nothing can check is shown as a warning, and runs only if you
  click **Run unverified copy as root…**.
- UnfairPlay saves a private decryption model, which Graft then moves into
  your own folder, as you.
- Canceling makes no changes. The step also stops by itself if it runs far
  longer than expected (15 minutes for most apps, longer for a very large
  one).

Decryption then works only for apps downloaded with that Apple ID. If you
switch Apple ID, in Graft or in the Mac App Store, click **Set up again…**
with an app installed under the new one.

### Get an app

On the app's page, **Get latest from App Store** downloads, decrypts and
keeps the App Store's latest version for builds. **Stop** cancels it and
deletes the download. If that version is already downloaded, nothing is
downloaded and the page says so. **Get again**, in the ⋯ menu beside Save
IPA…, asks first, then downloads, decrypts and keeps it again. The same menu
has **Check the App Store**, which asks the App Store for its current version
again.

- If your Apple ID doesn't have the app yet and it's free, the button becomes
  **Get (free)**. Graft asks first, then adds the app to your Apple ID's
  purchases at no cost, as Get in the App Store would, and downloads it.
- A paid app shows **Open in App Store** instead. Buy it there, then get it
  in Graft.
- Add App's Search offers "Download from the App Store after adding" once
  the App Store is set up.

### Get an older version

When a new version breaks a tweak, you can go back to one that worked.
**Get an older version…**, in the ⋯ menu on the app's page, lists the
versions the App Store still has for your Apple ID, newest first, with each
one's date. Graft reads ten at a time, and **Show more** reads the next ten.
Click **Get** on one, and Graft downloads, decrypts and keeps it as Get latest
does.

Graft then holds the app at that version: its builds use it, and the page
shows a "Held at 1.2.0" chip by the version, with "App Store: 1.4.0
available". **Get latest from App Store** ends the hold and gets the newest
version again. The hold is the app's App Store version, which Edit App's
Source group also shows. A version set there is a hold too; Get latest sets
it back to Latest.

- Only apps your Apple ID has. If it doesn't have the app yet, get it first.
- Apple doesn't serve every old version. One it won't describe or hand over
  says so, and you can choose another.
- The App Store sometimes has more than one build with the same version
  number. Graft numbers them from the oldest, so "1.2.0 (build 1 of 2)" is
  the older and "1.2.0 (build 2 of 2)" the newer, and hovering over one says
  which it is. Show more renumbers them when it finds an older one.
- Downloading one of those builds holds the app at that build: the page says
  "Held at 1.2.0 (build 1 of 2)", and builds use that build even when the other
  is downloaded too. A version typed in Edit App holds by number only:
  changing the App Store version there ends the hold on the build, and saving
  Edit App with it unchanged keeps it. In Terminal, `graft --set-app-options
  --app <name> --preferred-version <version>` holds that version by number.
- Dropping an IPA of the held version on the app, or decrypting it from a
  jailbroken device, holds the app at that version by number, with a warning:
  Graft can't tell which build an IPA it didn't download is, so builds use the
  one you gave it.
- If the connection stalls, the list stops, and **Try again** picks up where
  it stopped. A version that stalls twice in a row is marked as unavailable, and
  the list goes on.
- Some apps refuse to run once they're too old, and ask you to update.
- A version that's already downloaded is held without downloading it again,
  unless another build shares its number: a downloaded copy could be either,
  so Graft downloads the build you chose. Graft counts only the builds it has
  read: one with the same number further down, past Show more, isn't counted
  until it's read, and the downloaded copy is held by number. Click Show more
  first if there may be another.
- An old version may be one UnfairPlay can't verify (see
  [Decrypts UnfairPlay can't verify](#decrypts-unfairplay-cant-verify)).

### Privacy

The downloaded IPA carries your Apple ID and your license for the app. Graft
keeps it in a private temporary directory, deletes it afterward, and runs
UnfairPlay with `--strip-account-data`. It doesn't rely on that flag.

Every IPA Graft stages, from any source, has `iTunesMetadata.plist` (your
Apple ID and account ids) and every `SC_Info/` license directory removed, and
is checked for them before it goes into the cache.
- An IPA staged by an earlier version is cleaned the first time a build uses
  it, and so is anything a re-install or a Mac install hands over.
- If the cache can't be written (a full or read-only disk), the build warns
  and goes on from a cleaned copy instead. Only when no clean copy can be made
  does it stop, rather than ship the data.
- A sideload archive keeps the license files its signature seals, since
  removing them would break the install. Rebuild it to get rid of them.

What gets staged, built and put on a device doesn't identify you.

### Decrypts UnfairPlay can't verify

UnfairPlay checks the decrypted pages against Apple's own hashes. If it can't
(some older apps), Graft refuses the IPA and offers **Use anyway…**, which
says what that risks, then runs the same get or drop again. If such an app
crashes at launch, the decrypt is the likely cause.

## What Graft downloads, and when

Graft has no telemetry, analytics or crash reporting. Graft.app makes no
connections of its own: its CLI does, for something you asked for or a page
you opened; to look up the icon of an app that has none yet; once a day to
ask GitHub whether a newer Graft is out, and to download it; and once a day to
check whether your apps and tweaks have updates. Settings › Updates turns
off the daily checks and the download. Device names never leave your Mac,
and neither does what identifies a device, except for Open with JIT (below).

| When | Who it contacts | What for |
|---|---|---|
| You search the App Store, add an app, open an app's page, or plan or run an update; for an app with no icon yet, at launch, when the app list changes, and after a build or App Store get | Apple's iTunes lookup and search, and its artwork CDN | The app's version, price and icon |
| You search, download or update tweaks, or update an app | canister.me, and the repos you add | Tweak listings and downloads |
| A device's page or its Set up LiveContainer… sheet opens, Edit App opens for a LiveContainer app, or a LiveContainer install, certificate copy or removal on a device ends | GitHub | LiveContainer's releases |
| Once a day while Graft is open, unless Settings › Updates turns it off, and when you choose Help › Check for Updates… | GitHub (`api.github.com`), with nothing that identifies you or your Mac | Whether a newer Graft is out |
| At launch and once a day while Graft is open, and after a get, build, tweak update, update or change to an app's options or tweaks, or when Graft finds a device that an update waits for (at most every 10 minutes), unless Settings › Updates › Check apps for updates automatically is off; and when you click Check for updates now | Apple's public iTunes lookup (one request per App Store country), and canister.me for attached tweaks that didn't come from one of your repos | Your apps' bundle IDs and your attached tweaks' package IDs, to see whether newer versions are out. No Apple ID. |
| A newer Graft is out, unless Settings › Updates turns automatic updates off (then when you choose Update Graft) | GitHub's release files (`github.com`), with nothing that identifies you or your Mac | The new `Graft.zip` (`Graft-Intel.zip` for the Intel build), about 150 MB, once |
| A paid account with an App Store Connect key makes a profile, or a build signed with a profile Graft makes, or a LiveContainer install, targets a device missing from the saved list (Graft lists your registered devices; it never registers one) | Apple's App Store Connect API | Provisioning profiles |
| You sign in, get an app or an older version of one, list an app's older versions, or get a free one | Apple's App Store, through the bundled ipatool | Your sign-in, the license, the IPA, the versions' numbers and dates |
| The first App Store action on a Mac (usually the first sign-in) | PyPI (`files.pythonhosted.org`), and Apple's software CDN | ipatool's Unicorn emulator (a few MB) and its App Store components (about 320 MB), once |
| You open an app with JIT, and the device needs Apple's developer disk image: usually the first time after it restarts | GitHub (`raw.githubusercontent.com`), once per disk image version; and Apple's signing server, which approves the disk image for the device | The disk image (about 18 MB), and Apple's approval of it. Before iOS 27, Apple receives the device's chip ID and ECID (together they make up its UDID on recent devices), two one-time numbers, its board and security-domain IDs and security settings, and the disk image's checksums. On iOS 27, Apple receives the device's chip ID and UDID (which includes its ECID), a one-time number, and the disk image's checksums and version. |

About that first App Store action:
- Graft.app doesn't include Unicorn. The bundled ipatool downloads Unicorn
  2.1.4 from PyPI on first use, as upstream ipatool does, and checks it
  against the SHA-256 its source pins.
- Both downloads are cached in `~/Library/Caches/ipatool`, so they happen
  once, and again only for a new version.
- Offline, that first App Store action stops with "ipatool needs to download its App
  Store emulator (Unicorn, from PyPI) the first time; connect to the internet
  and try again."

UnfairPlay has no network code, and talking to your iPhone or iPad stays on
your Mac and your local network, but for one thing: Apple approves Open with
JIT's disk image for each device, from the device's chip ID. [What Graft connects to](docs/network.md)
lists every host, when, and what is sent.

## Updating your apps

Graft checks your apps for updates at launch and once a day while it's open:
a newer version on the App Store, a newer build of a tweak an app uses, or a
build that changed since it was last installed. An app with something to
update shows an Update chip in the sidebar, and its page says what, followed
by **Update…**: "Update available: App Store 4.2.0 · 1 tweak · for iPhone 15 Pro
and iPad mini".
- **Update…**, on the page or in the App menu, or a click on the app's
  Update chip, shows what will change, app by app, and each device it
  installs on, then does it when you click **Update**: the tweaks, the App
  Store download, one build, and an install on each device. While Update…
  waits, the chip opens the app's page only.
- **Update all (2)**, above the apps when two or more apps have an update,
  does the same for each of them.
- An update installs on every device the app is on: each iPhone or iPad
  you've delivered it to, and only the ones that need it. It never adds a
  device, and the device chosen for the next Build & Install doesn't apply:
  when one is chosen, the update line says "Update doesn't use the device
  chosen for the next build."
- A device that isn't connected, even one disconnected during the update,
  waits: the app's page says so ("iPad mini isn't connected. Connect it to
  install this update."), and the app's other devices still update. When you
  connect it, Graft checks again within 10 minutes and offers its install. An
  update that only waits for a device doesn't mark the app in the sidebar or
  count in Update all.
- For a device you no longer use (sold, reset, or retired), **Stop
  updating** ("Stop updating Example on iPad mini"), in the menu beside its
  line on the page or in the confirmation, stops updating that app there. It
  changes nothing on the device, and lasts until you install that app on that
  device again.
- Graft never buys or claims an app, and never ends a hold on a version:
  a held app still gets its tweak updates and install.
- After you reinstall an older build on a device, or when the last install
  can't be found there, the page says so and offers **Build & Install on
  iPad mini** for that device (one for each, when there are several), for you
  to click. Graft doesn't install it on its own.
- When a tweak is shared, its other apps need an install too: the
  confirmation says which, and **Also install … now** adds them.
- A tweak updates only from where it came from: the repo or Canister
  repository you downloaded it from. The confirmation says where each one comes
  from. When Graft can't verify an update (where the tweak came from isn't on
  record, that source doesn't use HTTPS, or it lists no checksum for it), the
  confirmation says why, and the tweak updates only if you turn on **Trust this
  source**. You're trusting the update the confirmation shows: if the source
  offers something else by the time it runs, Graft doesn't update that app
  and says so. On its own, such an update doesn't mark the app in the sidebar
  or count in Update all; the app's page says "1 tweak to confirm".
- **Stop** stops at once, except during an install or while a tweak is being
  swapped in, which finish first. **Stop now** cancels that install, and
  after three minutes **Force stop** ends it outright. The progress shows
  each device's install under its app, and how it went. **Try again**, for
  every app or for one device, picks up where it stopped.
- LiveContainer apps end up in LiveContainer's Documents on each device, to
  import there.
- Before the App Store is set up on this Mac (Settings › App Store), an
  update doesn't download from it: the page says so, with **Open App Store
  settings**, which opens Settings at that row.
- On an Intel Mac, a newer App Store version shows, and can't be downloaded:
  drop a newer decrypted IPA on the IPA section. With Graft's Intel
  download on an Apple silicon Mac, Graft.zip can download it.
- A check that can't reach the App Store or canister.me, as when your Mac is
  offline, keeps what the last online check found while nothing has changed
  on this Mac. After a change (an IPA you added, an install, a device you
  stopped updating), it shows what Graft knows without the network until it
  can check again. Graft tries again within the hour, and the confirmation
  says when it couldn't check online.

Settings › Updates › **Check apps for updates automatically** turns the
daily check off, and the checks after a download, build, tweak update,
update, change to an app's options or tweaks, or device change.
With it off, Graft checks only when you click **Check for updates now**,
there, in the sidebar or on an app's page, and the Update buttons show what
that check found. Beside the button, it says how the check went: up to date,
how many apps have updates, or that it couldn't check. The check sends your apps' bundle IDs to Apple's App
Store lookup and your tweaks' package IDs to canister.me, and nothing that
identifies you or your Mac. It opens no connection to your iPhone or iPad and
reads nothing from the keychain.

## Updating Graft

Graft updates itself. Once a day while it's open (or when you choose Help ›
Check for Updates…), it asks GitHub whether a newer version is out. If one is,
it downloads it in the background, then shows **Restart to Update** in a banner
at the bottom of the main window. If you don't restart, it installs the update
when you quit Graft. While Check for Updates… asks, the banner says "Checking
for Graft updates…".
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
- Settings › Updates has two switches for Graft: **Check for Graft updates
  automatically** and **Download and install updates automatically**. With
  the second off, the banner offers **Update Graft**, which downloads, checks
  and restarts when you choose it. Its third, **Check apps for updates
  automatically**, is for your apps (see
  [Updating your apps](#updating-your-apps)).
- Your config, apps and builds carry over, and so does your App Store
  sign-in.
- The Terminal command points into the app, so it updates too.
- Help › What's New… shows what changed in the latest release. It also opens
  by itself once, the first time a new version of Graft starts, on what's new
  since the version you used before. **Show earlier releases** adds the rest.

Graft can't update itself when it runs straight from Downloads (macOS runs a
read-only copy of an app it hasn't moved), or from a folder your account
can't change. The banner then says so and links to
[GitHub Releases](https://github.com/GreenglassT/Graft/releases): download the
new `Graft.zip` (or `Graft-Intel.zip`) there and replace the `Graft.app` in
`/Applications`. If an
update can't be installed, Graft keeps the version you have, says so the next
time it opens, and writes what happened to `~/Library/Logs/Graft/update.log`.

## Adding an app

Add App (**+** at the top of the sidebar) has four ways in. On a Mac that
can't get apps from the App Store, it opens on **From IPA**.

**Search**, the default. Type an app's name, and the App Store's iPhone apps
that match appear as you type, each with its icon, developer and price.
- Results come from the store in the sheet's Store picker. It starts at this
  Mac's region (System Settings › General › Language & Region). A territory
  such as Puerto Rico or Réunion uses the store its people shop in (US,
  France), and a region with no App Store uses the US store and says so.
- Choose one with the mouse or the arrow keys, choose its delivery, and click
  **Add** (or press Return). That adds it exactly as its App Store URL would.
- A paid app shows its price, and a listing that gives none says "Price
  unknown", never "Free". A result already in Graft says so ("In Graft", as
  on a device's page), and names the app it was added as.
- Apple's own apps can be found but not downloaded: iOS ships them, and only
  Apple can sign them.
- Apple limits how often one Mac can search. A term you already searched
  while the sheet is open is answered from memory, and if Apple does say no,
  the sheet says to try again shortly.

**From IPA:** drop an .ipa anywhere on Add App, or click **Choose IPA…**.
Graft reads the app's name, bundle ID, version, the oldest iOS it runs on and
whether it's for iPhone, iPad or both, and fills them in. Change the **Name**
if you like (it's what the sidebar shows; under it, **Command name** is what
the command line calls the app, with **Edit**), choose its delivery, and click
**Add**. The app is added with that IPA as its source.
- An IPA that is still encrypted is decrypted on the way in, on a Mac with
  Apple silicon where decryption is set up (Settings › App Store). That works
  for apps downloaded with the Apple ID decryption was set up with. Anywhere
  else, Add App says so, and **Add without IPA** adds the app on its own: give
  it a decrypted IPA on its page to build it.
- An app that's already in Graft is offered **Use this IPA for …**, which
  gives that app the file instead of adding it twice. When builds would use a
  newer copy Graft already has, a checkbox such as **Build from 21.16.2
  instead of 21.17.0** (on) holds the app at this IPA's version. While held,
  newer versions don't count as updates.
- Drop one IPA at a time. A file that isn't an IPA, is damaged or still
  downloading, or holds a link that points outside the app, is said plainly,
  and nothing is added. If macOS doesn't let Graft read the file, allow Graft
  in System Settings › Privacy & Security › Files and Folders.

**From URL:** paste the app's `apps.apple.com` link.

**Manual:** a name and a bundle ID, typed in, and the command name Graft
derives from the name.

**Which store an app is looked up in.** Graft remembers the store an app came
from (`store_country` in config.yaml), and checks its updates, its icon and
its price there. Edit App shows it under App Store and can change it.
- An app added from a URL keeps the store the URL names
  (`apps.apple.com/gb/...`, or the older `itunes.apple.com/gb/...`).
- An app with no store (from a URL that names none, or added by hand) is
  looked up in the store of this Mac's region, then in the US store. The
  first that sells it answers, and nothing is written. When neither has it, the
  error names both stores.
- A hand-written `store_country` that isn't an App Store is ignored, with a
  warning; `UK` is read as `GB`.

## Delivery

Each app has a delivery mode, LiveContainer or Sideload. An app added without
one is LiveContainer with a free Apple ID and Sideload with a paid account.
Add App starts on that one too, or on the one you chose last; a free Apple ID
has only LiveContainer. Graft writes the mode whenever it adds an app, so an
app keeps its mode if the config later changes account. Change it in the app's
Edit sheet.

### LiveContainer (recommended)

LiveContainer delivery builds the tweaked IPA unsigned and delivers it to
LiveContainer's `Documents` folder over USB or Wi-Fi. You then import it
inside LiveContainer, which runs it as a guest app.

Why this is the main path: a guest app keeps its **original bundle ID**, and
some apps tie sign-in to their original bundle ID. It also needs no
provisioning profile of its own, so zsign, the profile and the
device-in-profile checks are skipped for these builds.

How a delivery works:

1. Build & Install delivers `Documents/<name>.ipa` to LiveContainer. The
   app's page then says so: "Delivered to LiveContainer on iPhone 15 Pro.
   Import Photos in LiveContainer to finish."
2. On the device, open LiveContainer. The IPA is in its Documents; import it
   as an app. LiveContainer signs it on import, and that is when the tweaks
   start loading.
3. Optionally remove the delivered IPAs afterward, with **Remove certificate
   and IPAs…** in the ⋯ menu of the device's LiveContainer line.

Delivering is not installing: Graft can see what it put in Documents, not
whether you imported it. See [Delivery state](#delivery-state).

### Sideload (paid only)

Sideload delivery signs the IPA with zsign, using your `.p12` and profile, and
installs it on the device as a standalone app. The device's UDID must be
in the profile. Use this for apps that don't care about their bundle ID or
signing team. On a free Apple ID, building, re-installing or adding a sideload
app is refused.

On iOS 16 and later, an app signed with a development profile opens only with
Developer Mode on. Graft checks before building one and stops if it's off. A
real build first makes the switch appear in Settings › Privacy & Security ›
Developer Mode, which iOS hides until a development app is installed: turn it
on there, and confirm after the device restarts. The app's page then shows
a card that says Developer Mode is off on the device, where the switch is,
and "If it isn't listed, click Build & Install once to show it." While one
of your Sideload apps is signed with a development profile, each device's
page shows whether Developer Mode is on, Settings › Checks has a row for each
connected device, and the app's page says when it's off on the device the
build goes to, from Graft's last reading.
Ad hoc and enterprise profiles don't need it, nor do the apps
you import into LiveContainer. A LiveContainer Graft installs does: it's signed
with a development profile. Set up LiveContainer… shows whether Developer Mode
is on.

## LiveContainer

If LiveContainer is already on the device through SideStore, AltStore,
iloader or Impactor, Graft uses it as it is. With a paid account Graft can
also install and update LiveContainer itself, signed with your certificate so
that guest apps keep their logins.

A device's page has a LiveContainer line. It says which version is
installed and whether it's up to date ("LiveContainer 3.4.0 · up to date",
"LiveContainer 3.4.0 · 3.5.0 available" or "LiveContainer not installed"),
on either account, and who manages it when that matters. With a paid
account its button is named for what the device needs: **Install
LiveContainer…** when it has none, **Update LiveContainer…** (filled) when
a newer release is out, and **Set up LiveContainer…** otherwise. A free
account always sees **Set up LiveContainer…**: SideStore or iloader
installs and updates LiveContainer there. Each opens the same sheet, which
says the button's verb in its title and on its own button: "Install
LiveContainer on iPad mini" with **Install**, and likewise for Update and
Set up.
- The sheet does the whole setup. With a paid account, its **Set up** button
  (**Install** or **Update**, opened by those), the sheet's default (Return
  presses it), checks the device against your developer account (reading the
  registered devices again if the device is new to them), installs
  LiveContainer from its own GitHub releases, and copies the certificate to
  the device. It stops at a step that fails and says what's left. After a
  failed certificate step, Set up again copies the certificate without
  reinstalling. Under **Options**, **Install or update only** and
  **Copy certificate only** do one step at a time. While a step runs, the
  sheet stays open until it ends or you click **Stop**.
- The sheet then lists the steps on the device, naming it: Import Certificate
  in LiveContainer's Settings, JIT-Less Diagnose, import your apps, and
  Convert to Shared App. LiveContainer asks for your .p12's password on the
  device; Graft can't type it for you. Checking **Certificate imported**
  removes the certificate from the device at once, where LiveContainer's apps
  could read it.
- Set up and **Install or update only** need an App Store Connect key.
  Without one, the sheet says "Add an App Store Connect key in Settings ›
  Account and signing first.", with **Open App Store Connect key settings**,
  which opens Settings at that row. They install one LiveContainer, the
  primary, unless more are on the device already; select 2 and 3, under
  Options, for side-by-side copies. The sheet also shows whether Developer
  Mode is on, which a LiveContainer from Graft needs on iOS 16 and later,
  with **Check again** for after the device restarts.
- Closed and opened again for the same device, the sheet keeps what you
  chose there, the LiveContainers, the channel and **Certificate imported**,
  for as long as Graft runs. An install or update on that device that
  finishes starts them over.
- With a free Apple ID, the sheet has no Set up button. When LiveContainer is
  already on the device, it says which version it found, and the one step left
  is Import Certificate from SideStore. Otherwise it links to SideStore and
  iloader, which install LiveContainer with your Apple ID. Then it lists the
  same steps on the device.
- Where SideStore or AltStore is on the device, Set up is disabled, and the
  sheet's first step is Import Certificate from SideStore.
- While a certificate Graft copied to the device is still there, the page
  says so ("Certificate still on iPhone 15 Pro. Apps in LiveContainer can
  read it."), with **Remove certificate**.
- **Remove certificate and IPAs…**, in the ⋯ menu beside the LiveContainer
  button, is there whenever the device has a LiveContainer, whoever
  installed it. It asks first: it removes the signing certificate and the
  IPAs Graft delivered from LiveContainer's Documents folder, and nothing
  else.
- A LiveContainer with a wildcard signature can't keep its apps signed in,
  and the page says so: delete it on the device, which erases its data, then
  use Set up to install a copy that keeps sign-ins.

Up to three LiveContainers can be installed side by side, as
`com.kdt.livecontainer.<TEAM>` (the primary), `com.kdt.LiveContainer2.<TEAM>`
and `com.kdt.LiveContainer3.<TEAM>`. Every installer names them this way, with
its team ID, so Graft finds them on the device by bundle ID: a ten-character
team id after the name, whatever team it is, in any letter case. A free Apple
ID needs no team id in the config. System apps count too, so a LiveContainer
that TrollStore or a jailbreak installed (often as plain
`com.kdt.livecontainer`) is found, and so is one an on-device re-signer gave
some other suffix.

Which one a build pushes into, in this order:

1. the app's pin (the LiveContainer picker in its Edit sheet's Installation
   group, or
   `lc_bundle_id:` in config.yaml), in any letter case, or the id without its
   team suffix when that names exactly one. A pin that names nothing
   installed, or an app that isn't LiveContainer, stops the build with what
   was found; it's never quietly ignored;
2. the only LiveContainer on the device, whatever its bundle ID;
3. with a paid account, the configured team's primary;
4. the only primary (`com.kdt.livecontainer.<TEAM>`, or plain
   `com.kdt.livecontainer`).

Anything else stops the build with a list of what was found. That includes
plain `com.kdt.livecontainer` next to a `com.kdt.livecontainer.<TEAM>`: Graft
can't tell which one you import from, so it asks you to pin one rather than
guess. A build finds out before it injects anything: the push's target, and
whether its `<app>.ipa` name is free there, are checked ahead of cyan. The
sidebar names the LiveContainer a push would use, found the same way.

Notes:

- Installing LiveContainer needs an App Store Connect API key (Settings ›
  Account and signing › App Store Connect key) to download profiles. It also needs the App IDs above (plus the
  primary's extensions) registered at developer.apple.com with the App Groups
  capability and the group `group.com.SideStore.SideStore.<TEAM>` assigned.
  App groups can't be assigned through the API; if one is missing, the error
  names the App ID.
- On a device where AltStore or SideStore manages LiveContainer, Graft won't
  install over it, because replacing those copies would break every guest app
  signed through them. Update through AltStore or SideStore instead.
- **Copy certificate only** is for a LiveContainer Graft installed: it has
  no AltStore to take a certificate from, and its JIT-less mode needs one.
  Import it in LiveContainer's Settings, then check **Certificate imported**
  in the sheet, or click **Remove certificate** on the device's page.
  Until then the certificate sits where guest apps can read it.
- Graft never deletes or replaces a file in LiveContainer's Documents unless
  it knows the file is its own: a delivery record for that device and that
  LiveContainer, or, with no record (after a state reset, say), the file's
  SHA-256 matching one of that app's archived builds.
  - Remove certificate and IPAs… removes only the IPAs Graft's deliveries
    recorded and a certificate it recorded copying, and retires those
    records, so a file you later put there under the same name is yours.
  - An `AppleDevelopment.p12` with no record (one you put there yourself) is
    reported and left in place. Copying the certificate to the device
    replaces it only when its bytes are your configured `.p12`.
  - A build whose IPA name (`<app>.ipa`) is already taken by a file that isn't
    Graft's stops instead of overwriting it. Rename or remove that file in the
    Files app, then build again. A new delivery of Graft's own earlier file
    replaces it.

### What LiveContainer uses from an app's Info.plist

An app in LiveContainer runs inside LiveContainer. The app itself reads its
own Info.plist, so a version or an Info.plist key the app reads for itself
works. But iOS reads most settings that change how it treats an app from
LiveContainer's own Info.plist: full screen on iPad, Game Mode and the Files
app. And LiveContainer never checks an app's minimum iOS. For a
LiveContainer app, Edit App locks those options, or turns off their entries
in Add key, and says why (see [Advanced options](#advanced-options)).

- **Compatibility Mode.** With LiveContainer's per-app Compatibility Mode on,
  an iPhone-only app runs in an iPhone-sized window on iPad, and Run as an
  iPad app on iPad makes it fill the screen. With it off, every app already
  runs at LiveContainer's size, and the key changes nothing.
- **Game Mode.** Allow Game Mode has no effect in LiveContainer. Set it on a
  LiveContainer copy in LiveContainer's own Settings ("Install another
  LiveContainer", then Allow Game Mode and Set Category as Game).
- **Files.** iOS uses LiveContainer's own Files setting, which is already on,
  so Show its Documents in Files isn't used.
- **Orientation.** LiveContainer's own list limits what iOS allows on iPhone.
  Its Orientation Lock fixes an app's orientation there.
- **120 Hz.** LiveContainer already allows 120 Hz. Either way, the app has to
  ask for more than 60 Hz itself, and Graft hasn't confirmed the key changes
  anything.

## Other ways to get an IPA

A build needs a **decrypted** IPA of the app, staged in
`~/.cache/graft/ipas/`. Graft checks every Mach-O binary in it before
injecting and warns if any is still encrypted; the build carries on, but the
app will most likely not launch. With nothing staged, the build stops and
lists the ways to get one. The App Store route is above, under
[App Store downloads](#app-store-downloads).

### Bring your own

Drop the IPA on Add App to add the app from it (From IPA), or on an app's
IPA section to give it to that app. Graft checks that the IPA's bundle
ID matches the app's and stages it under its canonical name. An IPA that is still encrypted (straight from the App Store)
is decrypted with UnfairPlay on the way in if decryption is set up, and
refused if it isn't.

### Decrypt on a jailbroken device

**Dump an app**, on a device's page, dumps an installed app from your own
jailbroken iPhone or iPad, and **Add as app** turns the dump into an app.

| Where | What it needs |
|---|---|
| The device | A jailbreak, OpenSSH (from Sileo) and frida-server 16. The setup Graft is tested with is frida-server 16.6.6 on a rootless jailbreak. **Set up jailbreak dumping** gives the steps (below). |
| This Mac | Nothing to install. Graft reaches the device's SSH itself, over USB, and Graft.app carries the rest: [frida-ios-dump](https://github.com/AloneMonkey/frida-ios-dump) and [frida](https://frida.re) 16.6.6. |
| Optional | [bagbak](https://github.com/ChiChou/bagbak), a second dump tool, which needs Node: `npm install -g bagbak@4.0.3` for frida-server 16. Graft tries it only when it's installed, and it's untested (see below). |

**The switch.** Turn on **Dump apps from a jailbroken device** in
Settings › Jailbreak dumping, and each device's page has **Dump an app**. It's
off by default. With it off, Dump an app still shows on a device that looks
jailbroken, under the line "This iPhone appears to be jailbroken." and a
**Turn on dumping** button, and the device's installed apps have no Dump
button.

To tell, Graft checks whether an SSH server answers on the device, which a
stock iPhone or iPad doesn't have. It checks when the device connects (not
again within 5 minutes of an answer) and each time you open its page. That
check only reads the server's greeting: it never logs in and sends no
password. It asks over USB, so for a device on Wi-Fi alone it can't, and
only the switch shows the card.

**Dump an app.** Its first line says whether a dump can run. When every
check passes, the checks fold into one line, such as "Ready · Forum is in the
foreground", with **Details**; "Ready to try" means the tool that would run
hasn't been seen to dump against the device's frida-server. A failing check
shows in full, with its fix, and **Check again** asks again. With Dump an app
showing, opening the page also runs these checks, which log in to the device
as root with the password you stored, or your key. On a device with no
jailbreak, it says so in one line instead ("On-device dumping needs a
jailbroken device with frida-server…"), with **Show details** for the
checks.

**Dump Forum** (named for the app in the foreground) dumps that app.
**Dump** on a row of the device's installed apps dumps that app, opening it
first. The ⋯ menu beside the button holds two options: **Keep every
extension (fail instead of dropping)** and **Verbose**.

**The root password.** Graft copies the app from the device over SSH, so it
needs the device's root password. **Set root password…** stores it in your
login keychain, for that device only. When the SSH check fails, the button is
right under the first line; otherwise it's under **Details**. Graft never tries a password you didn't enter:
with no root password stored and no key set, the check says so and nothing
logs in. (Both dump tools would otherwise try the jailbreak's stock
password.) To use an SSH key instead, set `GRAFT_SSH_KEY` (and
`GRAFT_SSH_USER` if it isn't `root`).

**Set up jailbreak dumping.** While nothing can dump, or the device runs
another frida-server, **Set up…** under the first line opens a sheet that
lists what the device still needs, each with what to do: "Graft doesn't run
these steps. Run them in Terminal, then click Check again." **Check again**
asks the device again; with nothing left, the sheet says "Nothing is
missing." The sheet can list:

- **Root password**, with **Set root password…**. Until one is stored, the
  sheet can't give the frida-server steps: Graft logs in to read which
  frida-server the device runs and which jailbreak it has. It checks again
  once the password is saved.
- **SSH login**, when nothing answers on the device: install OpenSSH from
  Sileo, or, if it's installed, it has stopped, so respring or restart it.
  It's here too when the stored password was refused, with **Set root
  password…**.
- **frida-server 16.6.6**, when the device runs another frida-server, or
  none answers. The package comes from frida's
  [GitHub release](https://github.com/frida/frida/releases/tag/16.6.6), and
  Graft picks it for the jailbreak type it found:

  | Jailbreak | Package | SHA-256 |
  |---|---|---|
  | Rootless | `frida_16.6.6_iphoneos-arm64.deb` | `2049b5a22f41997f253481788de0fc61d222de95b65383f1b321af9fb4b30a70` |
  | Rootful (marked untested: never installed on a rootful device) | `frida_16.6.6_iphoneos-arm.deb` | `e0a58b8b050c895ddb76b09131917e7ecce9cbfa735e79370588952e308e8536` |

  The sheet gives two commands to run in Terminal on this Mac, in order,
  with **Copy**. The first downloads the package. The second checks it
  against that SHA-256, and only if it matches, copies it to the device and
  installs it as root, held with `apt-mark hold re.frida.server` so the
  package manager leaves it. They reach the device over USB through Graft
  itself (`graft --usbmux-connect`, as ssh's `ProxyCommand`), so there's
  nothing to install, and ssh asks for the device's root password unless you
  use a key.

  **If dpkg -i fails**, a disclosure under the commands, says what then: the
  old frida-server stays installed and running, but unheld. Fix apt (often
  `apt-get -f install`), then run the last step again, or hold it again with
  `apt-mark hold re.frida.server`.
- **frida**, when frida-server doesn't answer, with its fix. A
  device that no longer trusts this Mac shows up here: unlock it, unplug it
  and plug it back in, and tap Trust.
- **Dump tools**, while nothing can dump: why each tool can't run.

**How a dump runs.** Graft picks the dump tool, and falls back to the other
on its own:

- **frida-ios-dump**, the one Graft is tested with, against frida-server
  16.6.6. It attaches to the running app: Graft brings the app to the
  foreground first, launching it if needed, then copies the bundle over SSH.
- **bagbak**, optional and untested, tried only when it's installed. bagbak
  4.0.3 works with frida-server 16 and copies the bundle over SSH with the
  stored root password; it can't use a key. It hasn't finished a dump on the
  device we tested. On frida-server 17, which the bundled frida-ios-dump
  doesn't speak, Graft tries bagbak 5: it decrypts the main app, Graft copies
  the rest over SSH, and the extensions are left out. It didn't decrypt on
  the device we tested. When bagbak is the tool that would run, the card
  says "Ready to try", not "Ready".

A dump is always of the whole app, which is what gets verified and staged. A
dump that leaves app extensions encrypted (an extension built for a newer iOS
than the device runs) drops them and stages the rest, and says what it
removed. The app keeps working, minus those widgets and share extensions.

### IPAs

**IPAs**, in the sidebar, lists every IPA Graft keeps for builds, and marks
the one a build uses when a bundle ID has more than one ("Used for builds").
From there **Add as app** adds a dump as an app, **Install on Mac…** installs
it on this Mac with PlayCover, and the trash button deletes it. Delete
doesn't move the IPA to the Trash: it's gone, and a dumped one comes back
only by dumping the app again. IPAs are never pruned.

## Tweaks

- **Canister** searches canister.me. A download by package id is checked
  against Canister's published SHA-256, when Canister has one, and comes from
  the repository the result names.
- **Repos** adds APT repositories and lists their packages. Free repositories
  only; repos that need a login or payment aren't supported.
- After a download, Canister and Repos say which tweak it was and where to
  attach it: "Downloaded example-tweak. Attach it from an app's page." The
  line's tooltip names the file and its size.
- **Tweaks** lists your library (`~/.config/graft/tweaks/`), with the apps
  each tweak is attached to, or "Not attached to any app"; **Unused only**
  shows just those. **Check for updates** checks it for newer published
  versions, and **Update** on a tweak updates it, re-pointing the apps that
  use it. **Show in Finder** opens the tweaks folder, and Refresh (⌘R) reads
  it again. Deleting one an app still uses asks first, and offers **Detach
  and Delete**. Deleted tweaks go to the Trash.
- Graft names each download itself, `<package id>_<version>.deb` (with its
  architecture when the .deb names one). It keeps a download only if it's a
  .deb of the package and version it asked for, and never replaces a different
  tweak of the same name: delete that one first if you want the new one.
- Graft remembers where each tweak came from, and looks for its updates only
  there. For a tweak Graft has no record of, it finds where the file most
  likely came from, and asks you once: after you confirm one update, that
  source is on record. An update it can't verify (where the tweak came from
  isn't on record, the source doesn't use HTTPS, or it lists no checksum)
  says why on the tweak's row, and **Update** asks before it downloads it.

### Shared libraries

cyan bundles ElleKit as CydiaSubstrate and adds a few common frameworks when a
tweak links them, but not every shared library a tweak may link against
(color or settings libraries, for example). If a build fails with
`Library not loaded: @rpath/libexample.dylib`, put a sandbox-compatible copy of
that library in the tweaks folder and attach it to the app, as you would a
`.deb`.

### Rootless tweaks only

Tweaks built for RootHide depend on `libroothide.dylib`, which doesn't exist
outside a jailbreak. Use the rootless build from the developer's own
repository or releases.

## Building

Build & Install runs this pipeline. **Change**, after the device's name on
the same row, chooses the device. Build options (the ⌄ beside it) holds Dry run, Skip
install and Skip decryption check. Export IPA… exports the IPA without
delivering it (see [Exporting an IPA](#exporting-an-ipa)).

1. **Checks.** Tools, signing files, password, device, and that the device
   is in the profile. Only what the delivery mode needs is checked. Settings ›
   Checks, and `graft --check` in Terminal, check the same without
   building. There, no device connected is information ("not connected"), not
   a failure; a build that installs still needs one.
2. **The IPA.** The decrypted IPA Graft keeps in `~/.cache/graft/ipas/`.
3. **Decryption check.** The load commands of every Mach-O. Any that is still
   encrypted is reported as a warning naming the binary, and the build carries
   on.
4. **Inject.** cyan, with the app's tweaks and options. The original bundle ID
   is kept by default. cyan's output is meant to be re-signed: its modified
   binaries carry stale signatures until then. Every delivery re-signs before
   anything runs: zsign for Sideload, LiveContainer on import, SideStore or
   PlayCover on install. A LiveContainer build that isn't installed is for one
   of those signers.
5. **Sign** (Sideload only). zsign with your `.p12` and profile.
6. **Archive.** Copy the result to `~/.cache/graft/built/`.
7. **Deliver.** Copy into LiveContainer, or install on the device.
8. **Record.** Write the build to `~/.local/state/graft/log.sqlite` and apply
   archive retention.

**Stop**, beside Build & Install while a build runs, ends the build where it
is, after asking. The question says what stopping risks at that point, such
as "Nothing has reached iPhone 15 Pro yet. Stopping discards this build.", or
that stopping while Graft writes into LiveContainer can leave a partial file
in its Documents folder. A stopped build shows as Stopped, not as a failure,
and adds no row to Builds.

### Which device a build goes to

The top line of the app's build card says where Build & Install delivers
the app: "Delivers to LiveContainer on iPhone 15 Pro" for a LiveContainer
app, which you then import in LiveContainer, or "Installs on iPhone 15 Pro"
for a Sideload app. With no device chosen, a build goes to the default device
when it's connected, else to the only other device connected. With several
connected and none of them the default, the line says "Several devices are
connected: choose one for Build & Install.", and Build & Install waits until
you do. **Change** on that line lists the connected devices, with their iOS
version and, for a LiveContainer app, whether LiveContainer is on them.
Choosing one targets the next Build & Install only ("Next Build & Install:
iPad mini via LiveContainer · later builds: iPhone 15 Pro"); the ✕ clears it,
and it clears itself once that build starts installing or succeeds. A build
that fails or is stopped before installing keeps the selection for the retry.
A chosen device that's disconnected stops Build & Install too, until you
connect it or clear the selection. Updates don't use it: an update installs
on every device the app is on. The menu also makes a device the default. In Terminal, `--device <UDID>` does the
same for one build, and that device must be connected. When a build goes
somewhere other than the default, its log says where and why.

With no device connected, Build & Install waits, and the card says "No iPhone
or iPad connected.", with **Build without installing**. A device that's
locked, or asking whether to trust this Mac, is connected but can't be read:
the card and the device's row in the sidebar say to unlock it and tap Trust,
and Graft reads it again on its own, within a few seconds at first and every
half minute after.

For a LiveContainer app, a device without LiveContainer can't take the build:
the card says "LiveContainer isn't on iPhone 15 Pro" and offers **Install
LiveContainer…** for that device, named as on the device's page (**Set up
LiveContainer…** on a free Apple ID). With a paid account it also says "Sideload installs this app
without LiveContainer." with **Switch to Sideload**, which changes the app's delivery as Edit
App's Delivery does. When a Sideload build signed with a profile Graft makes, or
installing LiveContainer, goes to a device added to your developer account
since you last saved the App Store Connect key in Settings, Graft reads the
account's devices again first and saves the new list. A profile you made yourself isn't
changed. Graft never registers a device.

## Build history and retention

**Builds** lists every build. Each row has a button for its main action:
**Reinstall…**, which delivers the build's archive again without rebuilding,
or **Install on Mac…** for a build for this Mac. Double-click a row, or use
its ⋯ menu, for its saved log (View log…); the menu also has Reveal in
Finder and Copy build command.

Reinstall… asks first. It names the app, the build (its version and when it
was made) and the iPhone or iPad it installs on: the one the build went to,
else your default device, else the first one connected. When that device isn't
connected, it says so and installs nothing. Return reinstalls, and Escape
cancels.

A reinstall goes out the way the archive was built: an unsigned LiveContainer
archive is never installed as a standalone app, and a zsign-signed one is
never delivered to LiveContainer. If the app's delivery mode has changed since,
rebuild it.

After each successful build, all but the newest `archive_keep` archives **per
app version** go to the Trash (default 2; `0` keeps only the build just made).
- Grouping by version means rebuilds of one version never push out the last
  build of an older version, so you can always roll back to a version you
  shipped.
- Builds you can reinstall are kept first. An archive left by a build whose
  install failed only keeps a slot none of those needs.
- Archives an Apple TV needs for its weekly re-sign are kept as well, at any
  `archive_keep`.
- Archives go to the Trash, not straight to deletion, so the space comes back
  when you empty it. IPAs in IPAs are never pruned.

**Clean up old builds…** in Builds does the same at your `archive_keep`: it
says how many archives would go to the Trash, and moves them when you confirm.
Useful after lowering the setting. The button is disabled while a build runs.

A clean-up never moves an archive that is still in use.
- A build holds a lock from the moment it archives its IPA until its history
  entry is written, and a reinstall holds it until the archive is delivered.
- A Mac install copies a built archive under the lock and hands PlayCover the
  copy, since PlayCover reads the file after Graft has returned.
- A clean-up you start waits up to 30 seconds for them to finish, then stops
  with an error and moves nothing. A build's own clean-up doesn't wait: if
  another build is delivering, it skips this time and says so, and the next
  build catches up. Two clean-ups at once take turns.

## Advanced options

Each app's Edit sheet holds the changes Graft makes to the app on every
build, App Store updates included, in its groups: **General** (the name,
icon, version number and minimum iOS), **Source**, **Installation**,
**Modifications** and **Export options**. They're saved with the app in
config.yaml, so you set them once. Nothing is folded away.

- **Version number.** The version the app reports. It stays as set through every
  App Store update, which is the point when you set it to stop a
  forced-update prompt. Leave it empty to keep the app's own.
- **Minimum iOS.** Lets iOS install the app on an older version. For a
  Sideload app, Edit App says so: "The app may crash on older iOS if it uses
  newer features." A Sideload build for a device on an older iOS than the app
  needs stops before building and says which iOS the app needs.
- **Icon.** A square PNG or JPEG, at least 180 by 180 pixels. Graft keeps its
  own copy. Transparent parts show black on the Home Screen.
- **Remove the Apple Watch app.** Always on while Keep bundle ID is off: a
  new bundle ID always removes the Apple Watch app.
- **Show its Documents in Files.** Shows the app's Documents folder in the
  Files app. The folder appears there once the app saves a file in it.
- **Keep only arm64 code.** Leaves out code for other processors, so the IPA
  is smaller.
- **Info.plist keys.** Added to the app's Info.plist on every build. **Add
  key** lists the ones Graft knows: Full screen only on iPad, Run as an iPad
  app on iPad, Allow 120 Hz on ProMotion iPhones, Allow Game Mode (three keys)
  and Screen orientations. **Other key…** takes any key. Graft refuses the
  keys it sets itself, such as `CFBundleIdentifier`, and names the option to
  use: "Graft sets this itself: use Keep bundle ID." Graft adds keys; it can't
  remove them.
- **Export options.** Fakesign (for TrollStore) and Entitlements. Graft uses
  these only when you export an IPA (see
  [Exporting an IPA](#exporting-an-ipa)), and Graft hasn't tried them with
  TrollStore. For a Sideload app, the group says: "Sideload builds get only
  the entitlements your provisioning profile grants. Turn them on for this
  app's App ID at developer.apple.com; a wildcard App ID can't have any."

What the known keys do, as far as Graft has tried them on a device:

- **Allow Game Mode** works on Sideload. It has no effect in LiveContainer
  (see
  [What LiveContainer uses from an app's Info.plist](#what-livecontainer-uses-from-an-apps-infoplist)).
- **Run as an iPad app on iPad** works in LiveContainer only with the app's
  Compatibility Mode on.
- **Allow 120 Hz on ProMotion iPhones** is untested. It lifts iOS's 60 Hz cap
  on ProMotion iPhones, and the app still has to ask for more than 60 Hz
  itself.
- Graft hasn't tried **Full screen only on iPad** or **Run as an iPad app on
  iPad** on an iPad by Sideload yet.
- Under PlayCover on this Mac, Allow 120 Hz has no effect, and Graft hasn't
  tried the other keys, the icon or the version.

A key Graft hasn't tried for the app's delivery has a short tag on its row,
such as "untested" or "untested on iPad", with the full note in its tooltip,
and "untested" beside it in Add key.

Which builds use each option:

| Option | LiveContainer | Sideload | Export IPA | This Mac |
|---|---|---|---|---|
| Version number, icon, Watch app, arm64, Info.plist keys | yes | yes | yes | yes |
| Minimum iOS | no: LiveContainer doesn't check an app's minimum iOS | yes | yes | no: PlayCover lowers any minimum iOS above 11 to 11 |
| Show its Documents in Files | no: iOS uses LiveContainer's own Files setting, which is already on | yes | yes | no: a Mac has no Files app for iOS apps |
| Fakesign, entitlements | no | no | yes | no |

An option the app's delivery doesn't use is tagged in the sheet ("no effect
in LiveContainer", or "already on in LiveContainer"), and kept: it applies
again if you switch the app's delivery back. The build log says what was applied and what was left out. Graft checks
the built app afterward, and a build stops if cyan didn't apply an option.

Reinstall delivers an earlier build as it was built: a changed option needs a
new build.

## Delivery state

The app list and each app's page say whether a build would produce
something different from what was last delivered. On every delivery Graft
records a SHA-256 over what determines the build: the source IPA's bundle ID
and version, each tweak's filename and contents, the cyan options and the
delivery mode. Comparing that with what the config would produce gives one
of these. An app's page shows the first column's words on its status line (in
the line's tooltip while the line says why Build & Install waits), and
`--delivery-state` the second's:

| Status | `--delivery-state` | Means |
|---|---|---|
| Not delivered | `never` | Nothing has been delivered for this app: every app starts here. A device's page says "Not delivered" for an app delivered to other devices and not to that one. |
| Out of date | `stale` | Something changed since the last delivery; the reasons say what (for example `some-tweak.deb rebuilt since delivery` or `app version changed: 1.2.3 → 1.3.0`), in orange under the status line. The sidebar marks it with an "Out of date" chip, unless the app has an Update chip. |
| Up to date | `current` | Matches the last delivery. The status line says when: "Up to date · delivered 2m ago". With an update available, or no LiveContainer on the device the page builds for, it says only "Delivered 2m ago", and a device's page says the same of an app with an update due there. |
| Status unknown | `unknown` | Graft can't tell (for example a tweak file it can't read, or no IPA), and says so rather than guess. |

Tweak contents are hashed, not just names, because a tweak rebuilt from source
keeps its filename. The source IPA is identified, not hashed.

A changed advanced option the app's delivery uses makes it out of date too,
with a reason such as `reported version changed: (unset) → 99.0`,
`minimum iOS changed: 16.0 → 15.0`, `icon changed`,
`Info.plist keys changed: UIRequiresFullScreen` or
`Keep only arm64 code changed: no → yes`. One its delivery doesn't use
changes nothing.

Limits worth knowing:

- **Delivered is not installed.** For LiveContainer, Graft knows it wrote the
  file, not whether you imported it. **Check device**, at the end of a
  LiveContainer app's status line, lists LiveContainer's Documents and can
  only downgrade a state: a missing file means the record is out of date, but
  a present file doesn't prove an import.
- Check device looks on the device the app was last delivered to, and says
  which ("Checked iPad mini — the delivery record is correct."). Sideload apps don't
  have it.
- A reinstall of an archive that a recorded delivery shipped, byte for byte
  (usually the newest build), is compared like that delivery. Any other
  reinstalled archive reads out of date (`stale`), because what went into it
  wasn't recorded.

None of this blocks a build.

## Running builds on this Mac

On an Apple silicon Mac, an app's page has **Build for this Mac**, under
Build & Install and in Build options, which makes the build loadable under
PlayCover and installs it on this Mac with PlayCover. (On an Intel Mac,
PlayCover can't run, and the button is disabled.) An IPA in IPAs, or an
archived build, can be installed too, with **Install on Mac…**. Some tweak libraries import iOS
private frameworks that macOS doesn't have; for these Mac builds Graft bundles
a minimal stand-in instead. iPhone and iPad builds are never changed this way.

Graft.app carries that stand-in prebuilt, so a Mac build needs no Xcode. A
`graft` installed with pipx builds it on demand and needs full Xcode for that;
see [The CLI without the app](#the-cli-without-the-app-pipx).

Some tweaks need an iOS framework that macOS doesn't have at all. Graft won't
build such a tweak for this Mac, or hand over a build that has one, and says
which tweak, by its name in the Tweaks library, and which framework. iPhone and
iPad builds can still use it. A framework the app itself links only gets a
warning.

After handing a build over, Graft waits up to two minutes for PlayCover to
finish installing it, and says when it has. If it hasn't by then, check
PlayCover's window; if the install failed there, Install on Mac… on the build's
row in Builds tries again. Stop ends the wait, not the install.

PlayCover has two settings per app that matter here: keymapping, which turns
clicks into touches for games, and PlayChain. On an app's first handoff Graft
turns both off and says so, because keymapping makes a non-game's clicks miss
and PlayChain crashed apps the first time they saved a login. After that Graft
keeps whatever you set in PlayCover: turn keymapping back on for a game, and it
stays on when you rebuild.

Not every iPhone or iPad app runs under PlayCover, even without tweaks: some
open to a blank window, can't open their data, or have buttons that don't
respond. If an app doesn't work, try it without tweaks first (Install on Mac…
on its row in IPAs); if that fails too, PlayCover can't run that app.

Graft doesn't include PlayCover, and doesn't download or install it. When
PlayCover isn't installed, Build options says so ("PlayCover isn't
installed. Graft installs builds for this Mac with PlayCover, a free app
installed separately."), and **Get PlayCover**, there and beside Build for
this Mac in the app's build card, opens
[PlayCover's releases page](https://github.com/PlayCover/PlayCover/releases)
on GitHub in your browser. You can still build first: once PlayCover is
installed, Install on Mac… on the build's row in Builds installs it. If a
handover fails because PlayCover isn't installed, the error names the same
page.

## Exporting an IPA

If you sign apps on your iPhone or iPad, with an on-device signer and a
certificate service, or install them with TrollStore, Graft can give you the
IPA without delivering it. **Export IPA…**, in the IPA section beside Save
IPA…, builds the app as far as injecting its tweaks, then saves that IPA
where you choose. Its tooltip says what it holds: "Adds your tweaks and Edit
App options, unsigned. Sign it on your device, or install it with
TrollStore."

- **What the file is.** The app's decrypted IPA with its tweaks injected and
  the app's options applied, with your Apple ID's purchase data removed. How
  it's signed depends on the app's Export options in Edit App (see
  [Advanced options](#advanced-options)), and Graft says which as it saves
  the file:
  - **unsigned**, with neither set: the binaries cyan changed need
    re-signing before iOS runs them;
  - **fakesigned**, with Fakesign (for TrollStore) on;
  - **fakesigned, with the entitlements**, with Fakesign on and entitlements
    added;
  - **its main binary signed ad hoc with the entitlements**, with
    entitlements added and Fakesign off.
- **What to do with it.** Put it on your iPhone or iPad (in Files, say) and
  open it in your on-device signer, which signs it with your certificate and
  installs it. Or install it with TrollStore.
- **What Graft doesn't do.** It never signs with your certificate and sends
  nothing to a device, whatever the app's delivery mode, so a free Apple ID
  can export a Sideload app too. Graft only saves the file; moving it to the
  device is up to you.
- **It isn't a build in Builds.** An export adds no row to the build history
  and keeps no log, and archive clean-up never touches the file.
- **For your own devices.** It's an app your Apple ID owns or got for free.

The Save panel asks before replacing a file that's already there. Graft
builds the file in a temporary folder of its own and moves it to where you
chose once it's done, so a stopped or failed export leaves nothing in your
folder. Graft won't save into its own folders for IPAs and archived
builds, which it cleans up itself.

## Configuration

Settings holds what most people change: the default device, how many archives
to keep, the signing files on a paid account, the App Store Connect key, the
App Store sign-in, and the paths Graft uses. **Default device**, **Archived
builds kept** and **Default Apple TV** apply as soon as you change them. The
signing files, the Team ID and the tvOS profile are typed, so they wait for
**Save**, right under them, and **Revert** puts back what's saved. Each app's
Edit sheet, from **Edit App…** on its page (⌘E), holds its options.
Everything is stored in `~/.config/graft/config.yaml`
(`$XDG_CONFIG_HOME/graft` if set), which you can also edit by hand. A
configured app looks like this:

```yaml
signing:                                # paid only; leave it out for a free Apple ID
  cert: ~/.config/graft/AppleDevelopment.p12
  cert_password_env: GRAFT_P12_PASS     # when set, used instead of the Keychain's
  profile: ~/.config/graft/wildcard.mobileprovision
  team_id: ABCDE12345

cache_dir: ~/.cache/graft/ipas
tweaks_dir: ~/.config/graft/tweaks
archive_keep: 2                         # archived builds kept per app version
# default_device_udid: <UDID>

apps:
  example:
    bundle_id: com.example.app
    preferred_version: latest
    delivery: livecontainer             # or sideload
    store_country: "GB"                 # the App Store it's looked up in
    # lc_bundle_id: com.kdt.LiveContainer2.ABCDE12345   # pin a LiveContainer
    tweaks:
      - some-tweak.deb                  # files in tweaks_dir
    cyan:
      display_name: Example
      keep_bundle_id: true              # some apps tie sign-in to their original bundle ID
      strip_extensions: false
      strip_supported_devices: true
      compression_level: 6
      # Edit App's General, Modifications and Export options, each absent until set:
      # app_version: "99.0"
      # minimum_ios: "15.0"
      # icon: example-1a2b3c4d.png       # Graft's copy, in ~/.local/share/graft/icons
      # remove_watch_app: true
      # enable_documents: true
      # thin: true
      # info_plist:
      #   UIRequiresFullScreen: true
      # export_fakesign: true           # Export IPA only
      # export_entitlements:            # Export IPA only
      #   get-task-allow: true
```

The app re-reads your config each time its window comes back to the front, so
a change made in an editor or in Terminal shows without a relaunch. If
`config.yaml` doesn't parse, Settings says so at the top, shows the default
paths and saves nothing until it's fixed. Fix it in an editor, and the notice
clears when you come back to the window.

**Free or paid.** A config with no `signing:` section (or an empty one) is a
free Apple ID. `signing:` keys that end up at the top level (lost
indentation) are an error naming them, not a free config.
- **Add a paid account…** asks only for the `.p12` and the profile, then adds
  a `signing:` section to the config and keeps its apps, repos and settings.
  With a paid account an app with no delivery mode is a sideload app, so Graft
  writes LiveContainer delivery into each such app and says which. Nothing
  moves until you change one.
- **Switch to a free Apple ID…** removes the `signing:` section and keeps
  everything else. Apps with no delivery mode then go into LiveContainer. One
  set to Sideload stays set: the result lists those apps. A free Apple ID
  can't build an iPhone or iPad app on Sideload, and **Switch all to
  LiveContainer** (**Switch to LiveContainer** for one), the filled button
  until none is left, switches them, after asking. An Apple TV app is
  Sideload only, and builds through Xcode once Settings › Apple TV is set up.
- **Replace certificate and profile…** swaps in a new pair, its keychain
  password and the `signing:` section, keeps everything else, and puts the old
  ones back if any step fails. When the new pair belongs to another team, the
  old team's keychain password is removed.
- The paid setup checks that the `.p12` opens with its password and that the
  profile lists its certificate and hasn't expired. It copies both files into
  the config folder (0600, never through a link).

**Bundle ID.** Some apps tie sign-in to their original bundle ID;
`keep_bundle_id: true` (the default, Keep bundle ID in Edit App) preserves
it. With `keep_bundle_id: false` cyan renames it (to `new_bundle_id`, or the
original plus `.plus`) in both delivery modes, LiveContainer included.
Renaming the bundle ID also removes any Apple Watch app, which can't install
under a new ID.

**Advanced options.** Edit App's options (see
[Advanced options](#advanced-options)) write these into the app's `cyan:`
block. Quote a version (`"1.10"`), or YAML reads `1.10` as the number 1.1. A
value Graft can't use (a refused Info.plist key, a minimum iOS below 9) is
ignored with a warning, not an error.

**Per-app profiles (paid only).** "Create the provisioning profile
automatically" in an app's Edit sheet (`auto_profile: true`) has Graft create
and cache a profile for the app through the App Store Connect API;
`profile: <path>` points one app at a specific profile. Both apply to sideload
builds only, and Edit App shows the option only when Delivery is Sideload:
a LiveContainer app uses no profile.
- Make an API key at
  [App Store Connect](https://appstoreconnect.apple.com/access/integrations/api),
  then give it to Graft with **Add key…** on Settings › Account and signing ›
  App Store Connect key. Graft checks the key
  by listing your devices, and only then copies the `.p8` beside
  `config.yaml`.
- Setting a key replaces only the key and its devices. A `profile_cache_dir`
  you set by hand stays, and `device_udids` is refreshed every time with every
  enabled iPhone, iPad and iPod touch App Store Connect lists. To keep a list
  you curated, add `device_udids_pinned: true` to the `app_store_connect:`
  section.

**The lock file.** Graft takes a lock on `config.yaml.lock` beside the config
while it edits it, so the app and the CLI never write over each other. If you
keep the config in a dotfiles repository and symlink it, add
`config.yaml.lock` to that repository's `.gitignore`.

### Files

```
~/.config/graft/
├── config.yaml
├── config.yaml.lock
├── AppleDevelopment.p12
├── wildcard.mobileprovision
├── AuthKey_<KEY_ID>.p8  # App Store Connect API key
├── profiles/            # profiles made through that API
└── tweaks/              # .deb and .dylib files

~/.cache/graft/
├── ipas/                # staged decrypted IPAs (never pruned)
├── built/               # archived builds (newest archive_keep per app version)
├── artwork/             # cached app icons
└── updates/             # a newer Graft, downloaded and checked, until it's installed

~/.local/state/graft/
├── log.sqlite           # build history and delivery records
├── build-logs/          # saved event log of each --json build (so every build from the app)
├── repos/               # cached APT repository indexes
└── tweak-rollback/      # previous versions kept when a tweak is updated

~/.local/share/graft/    # tools a pipx install of Graft uses (frida-ios-dump, UnfairPlay), and this Mac's pairing with each Apple TV
├── icons/               # the icons you chose in Edit App
└── ddi/                 # Apple's developer disk image, kept for Open with JIT
```

These four `graft` directories are owner-only (0700): Graft creates them that
way and tightens them on every run if they aren't. IPAs, archived
builds, build logs and the `.p12` and profile the setup copies are written
0600. Graft changes nothing outside these directories, and leaves alone a
`graft` that is a symlink you made. The one exception is updating itself: it
replaces its own Graft.app, moves the old one to the Trash, and writes what it
did to `~/Library/Logs/Graft/update.log`.

Outside them, the App Store tools keep their own files: ipatool's sign-in in
your login keychain, its session cookies in `~/.ipatool` and its downloads in
`~/Library/Caches/ipatool`, and UnfairPlay's model in
`~/Library/Application Support/unfairplay/models`. [Removing
Graft](#removing-graft) lists everything.

## Troubleshooting

| Symptom | Likely cause |
|---|---|
| `ApplicationVerificationFailed` | The `.p12` and profile are from different teams, or the device's UDID isn't in the profile. |
| `MismatchedApplicationIdentifierEntitlement` | A copy of this app signed differently is already installed on the device (the App Store's, or an earlier build signed with another team or profile): delete it, or turn off Keep bundle ID in Edit App to install alongside it. Installing LiveContainer: delete an old zsign-signed copy on the device first. |
| `DeviceLocked` | Unlock the device. |
| `Developer Mode is off on <device>` | The device runs iOS 16 or later with Developer Mode off, and the app is signed with a development profile, so it wouldn't open. Turn it on in Settings › Privacy & Security › Developer Mode (a real build has made the switch appear), then confirm after the device restarts. |
| An app, such as an emulator, says it needs JIT | Click Open with JIT… on its page, in the build card's links or in Build options (see [Open Apps with JIT](docs/wiki/jit.md)). On iOS 26 and later, recent iPhones and iPads give JIT only to apps built to ask for it. |
| "… closed before it asked for JIT" | The app may not support JIT on that device, or its JIT setting needs to be the one that waits for a debugger. |
| "The connection to … dropped while Graft was opening … with JIT" | Reconnect the cable, close the app in the App Switcher, and open it with JIT again. |
| Build & Install, Update…, Update all or Reinstall waits with "Graft is opening … with JIT. Stop it first; an install would close it.", or Builds says "Reinstall… (stop Open with JIT first)" | That app is open with JIT, and an install would close it. Click Stop on the app's page, then try again. |
| Open with JIT is grayed out with "Graft can't read …" | The device is on the cable, but locked or not trusting this Mac. The tooltip says what to do, such as "Unlock it, then try again." |
| Open with JIT is grayed out with "Graft is already opening … with JIT on …. Stop it first; Graft opens one app with JIT at a time." | Graft opens one app with JIT at a time, on any device. Click Stop on that app's page or its device's page, then try again. |
| `wrong password` from zsign | The `.p12` password is wrong. |
| `Library not loaded: @rpath/libexample.dylib` | Add a copy of that library to the app's tweaks; see [Shared libraries](#shared-libraries). |
| `couldn't extract some-tweak.deb` | The download is probably an HTML error page; fetch it again. |
| A guest app in LiveContainer doesn't remember its login | LiveContainer was signed with a wildcard profile's entitlements (for example by zsign). Reinstall it from Graft with a paid account. |
| A dump from a jailbroken device times out | Check Dump an app on the device's page. Usually the frida majors differ, SSH to the device is down, or the app couldn't be brought to the foreground. |
| A device's page has no Dump an app | Turn on Dump apps from a jailbroken device in Settings › Jailbreak dumping. With it off, Dump an app shows only on a device where an SSH server answers, which Graft checks over USB. |
| `no LiveContainer found on the device` | LiveContainer isn't installed, or not under a bundle ID starting `com.kdt.livecontainer`. With a free Apple ID, install it through SideStore or iloader; see [Set up your Apple account](#1-set-up-your-apple-account). With a paid account, Graft can install it too. |
| `the device listed no apps at all, which is how a locked device answers` | The iPhone or iPad is locked, or hasn't been unlocked since it restarted. Unlock it, stay on the home screen, and try again. |
| `... already has a Documents/<app>.ipa that Graft did not push` | LiveContainer's Documents already holds a file with the name the push uses, and neither a record nor its bytes say Graft put it there (it may be your own copy). Rename or remove it in the Files app (On My iPhone or On My iPad > LiveContainer), then build again. |
| `lc_bundle_id ... is not installed` | The app is pinned to a LiveContainer that isn't on the device. Choose one in the LiveContainer picker in the app's Edit sheet (Installation), or Automatic to drop the pin. |
| Settings › Checks, or `graft --check`, says the device is "not connected" | No iPhone or iPad is connected. That's information, not a failure: a check installs nothing, so it needs no device. A build that installs still needs one: connect it with a USB cable and trust this Mac. |
| Settings › Checks shows a row in yellow | The device is locked, or Developer Mode is off on it: nothing failed, and the row says what to do on the device. Unlock it and keep it on the home screen, or turn on Developer Mode in Settings › Privacy & Security › Developer Mode; if it isn't listed, use Build & Install on any app's page once to show it. Then click Check again. |
| `couldn't reach usbmuxd` | macOS's service for talking to iPhones and iPads didn't answer. Reconnect the iPhone or iPad; if it persists, restart the Mac. |
| `several devices are connected: pick one` | More than one iPhone or iPad is connected and none is the default device. Choose one with Change on the app's build card (it's for the next Build & Install only), pass `--device <UDID>` in Terminal, or set a default device in Settings › Builds. |
| `... isn't registered in your developer account` | The device isn't one of your Apple Developer account's devices, so no profile can include it. Add it at developer.apple.com (Certificates, Identifiers & Profiles › Devices), then build again. Graft never registers a device for you. |
| `N LiveContainers are installed and Graft will not guess which to use` | There is no single primary: two LiveContainers installed by two Apple IDs, say, or a jailbreak's plain `com.kdt.livecontainer` next to an installer's `com.kdt.livecontainer.<TEAMID>`. Pin the app to one of the ids the error lists, in the LiveContainer picker in its Edit sheet. |
| `... needs a paid Apple Developer Program membership` | The config has no `signing:` section, so it is set up for a free Apple ID, and the action needs a paid one. Use LiveContainer delivery, or, with a paid membership, Settings › Add a paid account…; it keeps your apps. |
| Settings › App Store says "a sign-in Graft can't read: sign in again", or, with your own ipatool set in `config.yaml`, "a sign-in this ipatool can't read (another ipatool's?): sign in again" | Your sign-in was made by an ipatool this one can't read: with Graft's own, one you use in Terminal, or another version of Graft's; with your own, Graft.app's or another. Click Sign in…. |
| A decrypt fails as the wrong model or the wrong Apple ID | Decryption was set up with another Apple ID. Use the same Apple ID in Graft as in the Mac App Store, then click Set up again… in Settings › App Store. |
| Set up decryption… or Set up again… says this Mac's App Store state isn't there, or stops with "canonical input has no SIDB state" | macOS sometimes clears the state UnfairPlay reads, even for an app you've already opened. Open the app you chose once (the sheet's Open button does it), then set up again. In Terminal, the setup script exits 69 for this. |
| The first sign-in, or the first App Store action, fails with "Apple no longer serves the macOS 27.0.1 (26A434) restore image that ipatool 2.8.0 takes them from" | The bundled ipatool takes the App Store's frameworks from one macOS restore image, at a fixed Apple address, and checks every file it takes against its source's pins, so no other image can stand in. If Apple removes that file, a Mac that hasn't downloaded them yet can't get them; Apple's server then answers "403 Forbidden" (or "404 Not Found"), which the error's details show. A Mac whose ipatool already did (in `~/Library/Caches/ipatool`) isn't affected. Graft's update notice, or Help › Check for Updates…, says whether a later Graft is out (or look on [GitHub Releases](https://github.com/GreenglassT/Graft/releases)); a later Graft's ipatool will use an image Apple still serves. |
| Settings › App Store says "couldn't tell… your login keychain is locked" | Unlock the login keychain in Keychain Access, then refresh. Until then Settings offers neither Sign in… nor Sign out, Get latest from App Store and Get (free) refuse, and so do `graft --appstore-login` and `--appstore-logout` in Terminal. |
| "Graft.app is damaged: part of it is missing." | A file inside the app is missing. Download Graft again and replace this copy. |

## Removing Graft

Dragging Graft.app to the Trash removes the app and everything inside it. What
it made outside the app stays until you remove it.

**In the app:** Help › Remove Graft's Data… lists all of it, with sizes. Check
what to remove, then press Remove…. It waits while Graft is building,
installing, downloading or setting something up. When it's done, it says what
it removed: quit Graft, then move Graft.app to the Trash. Removing can't be
undone.

**In Terminal:**

```bash
graft --remove-data                          # list it all, with sizes; removes nothing
graft --remove-data --items all --dry-run    # what --items all would remove
graft --remove-data --items all              # every item marked "removed with all"
graft --remove-data --items all,passwords    # and your passwords
graft --remove-data --items cache,temp       # only these
```

This is the whole list, by the name `--items` takes:

| Item | What | Where |
|---|---|---|
| `config` | Your setup: `config.yaml`, the `.p12` and profile Graft copied in when you set it up, your App Store Connect key and the profiles made with it, and your tweaks. The files you picked during setup stay where they were. | `~/.config/graft` |
| `cache` | IPAs, archived builds and icons, often several GB | `~/.cache/graft` |
| `state` | Build history and logs, repository indexes, earlier versions of tweaks you updated, Graft's record of its App Store sign-in, the names of the iPhones and iPads Graft has seen, the PlayCover settings it keeps for your apps, which devices you stopped updating an app on, and which App Store versions your Apple ID was refused | `~/.local/state/graft` |
| `data` | Tools a pipx install of Graft uses (frida-ios-dump and UnfairPlay), the icons you chose in Edit App, Apple's developer disk image, kept for Open with JIT (about 18 MB), and this Mac's pairing with each Apple TV | `~/.local/share/graft` |
| `legacy` | `tweak-build` folders from before the rename that Graft left beside its own, because both held files. Only when you name it. | `~/.config/tweak-build` and the like |
| `appstore-signin` | Your App Store sign-in: three items in your login keychain (service `ipatool-auth.service`, accounts `account`, `anisette-v4` and `kbsync-v1`) and ipatool's session cookies. Off when another ipatool made the sign-in. | the keychain, and `~/.ipatool` (or `$XDG_STATE_HOME/ipatool`) |
| `ipatool-cache` | ipatool's App Store components and its Unicorn emulator, about 320 MB | `~/Library/Caches/ipatool`, and `ipatool-*` folders in your temp folder |
| `unfairplay-model` | The decryption model Set up decryption… made | `~/Library/Application Support/unfairplay` |
| `passwords` | Your `.p12` and SSH passwords. Only when you name it. | your login keychain, service `graft` (or `tweak-build` from before the rename), accounts `p12-<team id>` and `ssh-<device UDID>` |
| `graft-link` | `graft` for Terminal, when it's a link into Graft.app | `~/.local/bin/graft` |
| `app-settings` | The app's own settings. The app removes these; in Terminal, `defaults delete com.greenglasst.graft`. | `~/Library/Preferences/com.greenglasst.graft.plist` |
| `update-log` | The update log: what Graft wrote each time it updated itself, and the last rebuild's output for an app built from source | `~/Library/Logs/Graft` |
| `temp` | Temporary folders a stopped build, signing or install left behind, more than an hour old, and the rebuild marker of an app built from source | your temp folder (`$TMPDIR`), `~/Library/Caches/Graft` |

Keychain items are found and removed by their service and account only, and
nothing is asked of the keychain while it's locked. If you use ipatool or
UnfairPlay on their own, they use the same sign-in, components and model, and
removing them affects those too.

Never removed, and listed under "Not removed": anything `config.yaml` points
to outside these folders (`cache_dir`, `built_dir`, `tweaks_dir`, `state_dir`,
the signing files, the App Store Connect key and its profiles), a model folder
set by `appstore.unfairplay_models` or `UNFAIRPLAY_MODEL_DIR`, a `graft` folder
that is a link you made, and a `~/.local/bin/graft` that isn't Graft.app's (a
pipx one is removed with `pipx uninstall graft-ipa`).

If you set `XDG_CONFIG_HOME`, `XDG_CACHE_HOME`, `XDG_STATE_HOME` or
`XDG_DATA_HOME`, the four `graft` folders are under those instead. Builds and
tweaks Graft moved to the Trash stay there until you empty it. The Mac App
Store app you set up decryption with, PlayCover and the apps you installed on
this Mac with it, and LiveContainer and the apps on your devices, are yours to
keep or delete.

To do it by hand instead, delete what the table lists. For the keychain items,
search Keychain Access for `ipatool-auth.service` or `graft`.

## Graft in Terminal

Optional. Everything above works without it.

### Install graft for Terminal

In Graft.app, open Settings › Command-line tool and press **Install graft for
Terminal**. It links the app's own `graft` into `~/.local/bin`.
- If `~/.local/bin` isn't on your shell's PATH, the section shows the line to
  add to your shell's startup file, with a Copy button. Open a new Terminal
  window afterward.
- The command runs the CLI inside the app, so it updates with the app, and
  Terminal and the app can't drift apart.
- If another `graft` is already in `~/.local/bin` (a pipx install, say), the
  section says where it points and offers **Replace…**. If a `graft` earlier
  on your PATH would win, it says that one is what Terminal runs.
- Move Graft.app to Applications first: the button won't link a copy running
  from a disk image or from where macOS put a downloaded app it moved aside.

### The CLI without the app (pipx)

To use Graft without the app, or to run it from source, install the CLI with
pipx:

```bash
pipx install git+https://github.com/GreenglassT/Graft     # brew install pipx, if you need it
pipx ensurepath
```

`pipx ensurepath` adds `~/.local/bin` to your PATH, so open a new terminal
afterward for the `graft` command to be found.
- It needs Python 3.11 or later (the test suite passes on 3.11, 3.12, 3.13
  and 3.14).
- Graft.app never uses a pipx install. It always runs the copy inside it.
- To update it, run `pipx reinstall graft-ipa`. Once a new version is tagged on
  GitHub, `pipx upgrade graft-ipa` works too.

A pipx install doesn't include the tools Graft.app carries. Install the ones
you use yourself:

| Tool | Used for | Install |
|---|---|---|
| `cyan` ([pyzule-rw](https://github.com/asdfzxcvbn/pyzule-rw)) | injecting tweaks | `pipx install --force https://github.com/asdfzxcvbn/pyzule-rw/archive/04a40f2aa65ec9cb36127f74d52ae4ef71377c50.zip` (the commit tagged v1.4.4, the release Graft is tested with) |
| `zsign` | signing, for Sideload delivery (paid only) | `brew install zsign` |
| [ipatool](https://github.com/majd/ipatool) 2.8.0 | App Store downloads | `graft --appstore-status` prints the commands that download the release for your Mac's processor and put it at `~/.local/bin/ipatool`. Use 2.8.0: 2.8.1 has a download bug, and Graft refuses it. |
| [UnfairPlay](https://github.com/DrWhax/unfairplay) v0.4.0 | decrypting App Store downloads, on Apple silicon | A Go program, built from source to `~/.local/share/graft/unfairplay/unfairplay`. `graft --appstore-status` prints the clone, checkout and `go build` commands. |
| [frida-ios-dump](https://github.com/AloneMonkey/frida-ios-dump) at `56e99b2`, its last commit for frida 16 | dumping from a jailbroken device | Cloned to `~/.local/share/graft/frida-ios-dump`, with a `.venv` there holding frida 16, paramiko, scp and tqdm. `graft --decrypt-check` prints the command that sets it up. |
| Full Xcode, selected (`sudo xcode-select -s /Applications/Xcode.app/Contents/Developer`) | a PlayCover build whose tweak links an iOS private framework | The stand-in framework is compiled with Xcode's iOS SDK, which the Command Line Tools don't have. Only such a build needs it, and only at that step; `--check` doesn't look for it. |

`graft --check` lists each missing tool with the command that installs it, and
only the tools your apps' delivery modes use: zsign only when some app
sideloads (or, on a paid config with no apps yet, since a new app sideloads by
default). The `brew` commands need [Homebrew](https://brew.sh), and `--check`
says so when it isn't installed. Neither kind of install needs
libimobiledevice or the Xcode Command Line Tools for iPhone and iPad builds:
Graft reads binaries and installs apps itself, through pymobiledevice3.

Where each tool comes from:

- **cyan and zsign:** Graft.app's own copy, then your PATH. config.yaml has no
  setting for either.
- **frida-ios-dump:** `GRAFT_FRIDA_IOS_DUMP` when it's set, then Graft.app's
  own copy, run with Graft.app's Python and its frida 16.6.6, then
  `~/.local/share/graft/frida-ios-dump`.
- **ipatool and UnfairPlay:** a path you set in config.yaml, then Graft.app's
  copy, then their usual install location, then your PATH (so a Homebrew
  ipatool is found too).
  - Set them in an `appstore:` section (`ipatool:`, `unfairplay:`,
    `unfairplay_models:`), as full paths starting with `/` or `~/`. A relative
    one is ignored, with a warning each time Graft runs, and read as not set.
  - A path you set that points at nothing (you removed that ipatool, say):
    Graft.app, and the `graft` it links for Terminal, run their own copy
    instead, and `--appstore-status` notes the setting it passed over. Remove
    the key to stop the note. A pipx `graft` reports the tool as missing at
    that path.
  - An `appstore.ipatool` of `~/.local/bin/ipatool`, or an
    `appstore.unfairplay` of `~/.local/share/graft/unfairplay/unfairplay`,
    counts as not set, so Graft.app's copy still comes first.
    `--appstore-status` says so for ipatool, and marks the UnfairPlay that
    runs "(bundled)". To make your own ipatool win, put it somewhere else and
    set the path.
  - Without `unfairplay_models:`, Graft uses UnfairPlay's own default:
    `UNFAIRPLAY_MODEL_DIR` if set, else
    `~/Library/Application Support/unfairplay/models`.
  - Setting up decryption in Graft.app always uses Graft.app's own UnfairPlay,
    because that step runs it as root.

`--check` and `--appstore-status` say which copy they found, and mark
Graft.app's own "(bundled)".

### Quick start in Terminal

With a free Apple ID (do the device steps under
[Set up your Apple account](#1-set-up-your-apple-account) first):

```bash
graft --init                        # answer no to the paid-membership question
graft --check                       # tools, the device, and LiveContainer on it
graft --appstore-search "example"   # find it: name, developer, price, bundle id
graft --add-app https://apps.apple.com/app/id123456789   # delivery: livecontainer
graft --provide-ipa ~/Downloads/Example.ipa --app example
graft --attach-tweak some-tweak.deb --app example
graft example                       # build and push into LiveContainer
```

With a paid Apple Developer account:

```bash
graft --init                        # answer yes: asks for the .p12 and profile, copies
                                    # them into ~/.config/graft/ and writes config.yaml
graft --set-p12-password            # store the .p12 password in the Keychain
graft --check
graft --add-app https://apps.apple.com/app/id123456789 --delivery livecontainer
graft --list                        # shows the name it was added under, e.g. "example"
graft --provide-ipa ~/Downloads/Example.ipa --app example
graft --search "some tweak"
graft --fetch com.example.sometweak         # downloads into ~/.config/graft/tweaks/
graft --attach-tweak some-tweak.deb --app example
graft example
```

If `--init` couldn't read the team id from the profile, it writes `team_id:
REPLACEME`. Set the real one with `graft --set-settings --signing-team-id
<TEAM>` before `--set-p12-password`: the Keychain entry is keyed by team id,
so `--set-p12-password` refuses until it's set. Instead of the Keychain, you
can export the variable named by `signing.cert_password_env`. When that
variable is set and not empty, builds use it rather than the Keychain's
password, so unset it once you store a new password in the Keychain.

`graft --init --account free` and `graft --init --account paid --p12 <file>
--profile <file>` do what answering the questions does, and are what the app
runs.
- The paid one reads the `.p12` password from stdin (one line), or asks for it
  without echo in Terminal, and makes the same checks as the app.
- Neither touches a config that doesn't parse.
- On a paid config, `--account paid` refuses unless given `--replace` (the
  app's Replace certificate and profile…), and `--account free` switches it
  to a free Apple ID (the app's Switch to a free Apple ID…): it removes the
  `signing:` section and keeps the apps, repos and settings. On a free config,
  `--account paid` adds the paid account (Add a paid account…).
- `--dry-run` checks everything and writes nothing.
- The interactive `--init` copies the files it's given as they are, so an
  expired profile shows up in `--check`, and a certificate the profile doesn't
  list only when the device refuses the install.
- `--config <path>` works with any of these, for a config somewhere else. The
  app always uses the default one.

### CLI reference

Almost every command takes `--json` (see [Scripting](#scripting)), and every
one takes `--config <path>`. `graft --help` lists every flag but
`--describe` (see [Scripting](#scripting)).

**Apps**

```bash
graft --list                                       # apps: bundle id, pin, tweaks, delivery state, store (--json: account, mode)
graft --appstore-search "example"                  # iPhone apps that match, from this Mac's region's store
graft --appstore-search "example" --country GB --limit 10
graft --add-app https://apps.apple.com/app/id123456789 [--delivery livecontainer]
graft --add-app-manual --name example --bundle-id com.example.app --display-name Example --store-country GB
graft --add-app-manual --provide-ipa ~/Downloads/Example.ipa      # the app, from the IPA's own name and bundle id, then the IPA staged for it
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

**App options**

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

For the advanced options (see [Advanced options](#advanced-options)),
`--set-app-options` also takes `--minimum-ios`, `--[no-]remove-watch-app`,
`--[no-]enable-documents`, `--[no-]thin`, `--[no-]export-fakesign` and
`--export-entitlements`, besides the three above. `--info-plist` and
`--export-entitlements` take a JSON object and replace the whole list.
`--describe`'s `app_option_targets` says which builds use each. One the app's
delivery doesn't use still saves, with a warning; the two export options, used
only by `--export-ipa`, save without one.

**App Store**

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
  call a newer one an update. A plain `--appstore-get` lets go of the hold.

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

**Other IPA sources**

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

**Tweaks and repos**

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

**Building**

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
[Exporting an IPA](#exporting-an-ipa)). It takes one app, refuses `--device`,
`--skip-install` and `--for-playcover`, and won't replace a file that's
already there unless you add `--overwrite`. Under `--json` its last event
before `build-end` is `ipa-exported`, with the file's `path`.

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
last event is `{"type": "build-end", "ok": false, "stopped": true, "error":
null, ...}`.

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
a second Stop ends the install too.

`--drop-update-target APP --device UDID` stops updating an app on a device
it was installed on, for a device that's gone (sold, retired or reset), until
the app is installed there again. It changes nothing on any device.

**Build history and delivery state**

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
`--prune-builds`, `--init --account` and `--remove-data --items`.
Every other command refuses it, before doing anything, rather than running for
real under a flag that said it wouldn't.

**LiveContainer**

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

**Devices**

```bash
graft --devices                     # connected devices over USB and Wi-Fi
graft --device-info [--device <UDID>]   # storage, battery, Developer Mode
graft --device-apps [--with-icons]  # user apps on the device
```

**Open with JIT**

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
app that's part of iOS (`com.apple.*`). [Open Apps with JIT](docs/wiki/jit.md) says which
devices need apps to ask, and what Graft.app shows.

A failed `--jit`, `--jit-prepare` or `--jit-remove-ddi` exits 23. Developer
Mode off exits 3, a LiveContainer problem 21, several devices connected with
none named 22, and a refused option, such as `--bundle-id com.apple.…`, 2.

**Settings and account**

```bash
graft --settings                    # the global settings
graft --set-settings --default-device <UDID>      # '' to unset
graft --set-settings --archive-keep 3
graft --set-settings --signing-cert <file> --signing-profile <file> --signing-team-id ABCDE12345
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

`--set-settings --signing-*` refuses on a free config rather than write part of
a `signing:` section, which would leave a config that no longer loads. To
switch account in Terminal, run `graft --init` again: on a free config it
offers to add a paid account, and on a paid one to switch to a free Apple ID,
keeping apps, repos and settings either way.

### Scripting

`--json` turns a command's output into newline-delimited JSON events on
stdout. Every stdout line is one JSON object, and any command's narration and
warnings go to stderr. This is how the Mac app talks to the CLI.
- Notices from before the command runs (a directory moved to its new name, an
  old environment variable still set) are `log` events with `"source":
  "startup"`.
- `--list` starts with one `account` event, `{"type":"account","account":"free"}`
  or `"paid"`, even when no apps are configured. The `app` events after it and
  the `preflight-end` event from `--check` carry the same `account` field.
- `graft --describe` prints the contract the app relies on: every flag and
  every event type. `--help` doesn't list it.

A few commands don't answer in events. `--init` without `--account` refuses
`--json`. `--version`, `--setup-portal` and the password prompts ignore it,
and so do three whose output is fixed already: `--build-log` prints the saved
log as it is (JSON Lines, since only builds run with `--json` save one),
`--describe` always prints JSON, and `--reveal-build` prints nothing.

### Environment variables

| Variable | Meaning |
|---|---|
| the one named by `signing.cert_password_env` | `.p12` password: when set and not empty, used instead of the Keychain's |
| `GRAFT_SSH_USER`, `GRAFT_SSH_PASS`, `GRAFT_SSH_KEY` | SSH to a jailbroken device, for a dump |
| `GRAFT_FRIDA_IOS_DUMP` | a frida-ios-dump of your own to dump with instead of Graft.app's: a folder holding its `dump.py` and a `.venv` with frida 16 |
| `UNFAIRPLAY_MODEL_DIR` | UnfairPlay's own: where its model lives |
| `XDG_CONFIG_HOME`, `XDG_CACHE_HOME`, `XDG_STATE_HOME`, `XDG_DATA_HOME` | move Graft's directories |
| `HTTPS_PROXY`, `HTTP_PROXY`, `NO_PROXY` (and the lower-case forms) | send Graft's requests through a proxy |
| `REQUESTS_CA_BUNDLE`, `SSL_CERT_FILE`, `CURL_CA_BUNDLE`, `SSL_CERT_DIR` | trust another CA, such as a TLS-inspecting proxy's root |

Graft.app reads these from your login shell when it starts, and again when you
click Check again (on the setup screen, beside Settings' PATH line, or in
Settings › Checks), at most once every 10 seconds.
- It runs the shell as an interactive login shell, given 5 seconds. csh and
  tcsh run as interactive shells, which read `~/.tcshrc` or `~/.cshrc` but not
  `~/.login`.
- So a variable exported in `~/.zshrc` or `~/.zprofile` reaches the CLI it
  runs, as do your `PATH` additions and `XDG_*` directories.
- `PYTHON*` variables and the color switches (`FORCE_COLOR`, `TTY_COMPATIBLE`,
  `TTY_INTERACTIVE`, `PY_COLORS`, `CLICOLOR_FORCE`) are never passed on.
- If the shell doesn't answer, the app carries on without them (or, on a later
  Check again, with what it read before), and a startup file that hangs is
  stopped along with everything it started.
- On a Mac without the Xcode Command Line Tools, a startup file that runs one
  of their commands (`git`, say) can make macOS offer to install them when
  Graft starts, as opening a Terminal window would. Graft doesn't need them:
  cancel, or install them.

#### Behind a proxy

Graft's own requests (iTunes lookups, Canister, repos, LiveContainer's
releases) honor the proxy variables. Graft.app's bundled Python trusts the CA
certificates it ships (certifi) and `/etc/ssl/cert.pem`, never the macOS
Keychain, so a proxy that re-signs TLS needs its root named in a CA variable:
export `REQUESTS_CA_BUNDLE=/path/to/corp-ca.pem` (a PEM file holding the
proxy's root, plus the public roots if you want the rest of the internet too).

In Graft.app, and in the `graft` it links into `~/.local/bin`, each of
`REQUESTS_CA_BUNDLE`, `SSL_CERT_FILE` and `CURL_CA_BUNDLE` is used only when
it names an existing, readable file by an absolute path, and `SSL_CERT_DIR`
only when it names an existing folder. Otherwise it's ignored, so a stale
export can't break every connection. `OPENSSL_CONF` and `OPENSSL_ENGINES`
are always ignored there: they're meant for another OpenSSL. The pipx CLI
passes all of these through untouched. ipatool and UnfairPlay are Go programs
and use the macOS trust settings, Keychain included.

### Troubleshooting a pipx install

| Symptom | Likely cause |
|---|---|
| `killed: 9` from zsign | Quarantine attribute on a zsign you installed: `xattr -cr "$(which zsign)"`. |
| A PlayCover build stops saying it needs Xcode | The tweak links an iOS private framework, and the pipx CLI builds its stand-in with Xcode's iOS SDK. Install and select full Xcode, or build from Graft.app, which carries the stand-in. |

## Scripting and AI agents

Graft is fully scriptable. Every action in the app is a `graft` command,
almost every command answers in JSON with `--json`, and `graft --describe`
lists every flag and event (see [Scripting](#scripting)). So an AI coding
agent that runs Terminal commands on your Mac can drive Graft from a request
in plain English. [AGENTS.md](AGENTS.md) tells an agent how, and what to
leave to you: the App Store sign-in, every password, decryption setup and any
purchase, and a yes before it changes your device.
[Use Graft from an AI Agent](docs/wiki/ai-agents.md) shows how to set one up,
with example requests.

A full run, from the App Store search to the device:

```bash
graft --appstore-search "Example App" --json
graft --add-app https://apps.apple.com/app/id123456789 --json   # app-added: its name, "example"
graft --appstore-get --app example --json
graft --search "some tweak" --json
graft --fetch com.example.sometweak --json                      # canister-fetch-end: its filename
graft --attach-tweak some-tweak.deb --app example --json
graft example --json                                            # build and deliver
graft --delivery-state --app example --json
```

## Building the app from source

```bash
brew install xcodegen
cd Graft && xcodegen generate
open Graft.xcodeproj
```

Or from the command line:

```bash
xcodebuild -project Graft/Graft.xcodeproj -scheme Graft -configuration Debug \
  -destination 'platform=macOS' build
```

Build Debug: it runs the `graft` it finds on your PATH, and its setup screen
first shows the commands that install the CLI, each with a Copy button.
Release builds come from `scripts/graft-release`, below. A plain Xcode Release
build has no CLI inside it, so it opens on a screen saying so.

Tests:

```bash
python3 -m venv .venv && .venv/bin/pip install -e '.[dev]'
.venv/bin/python -m pytest
cd Graft && TEST_RUNNER_PATH="$PWD/../.venv/bin:/usr/bin:/bin:/usr/sbin:/sbin" \
  xcodebuild test -scheme Graft -destination 'platform=macOS'
```

The app is SwiftUI. It runs the `graft` CLI as a subprocess for every action
and reads its `--json` events. Both share `config.yaml` and `log.sqlite`, and
there's no daemon.
- A release build carries the CLI and its own Python inside the app.
- A build from Xcode runs the CLI it finds on your PATH, such as the repo's
  venv.

`scripts/graft-release` builds the distributable app: everything bundled for
one processor (`Graft.zip` for Apple silicon, `Graft-Intel.zip` for Intel
Macs, with `--arch x86_64`), with a universal app executable in both, so
`Graft.zip` opened on an Intel Mac shows a screen that names
`Graft-Intel.zip`. Each is built for its own oldest macOS, 14.0 for
`Graft.zip` and 13.0 for `Graft-Intel.zip`. It's signed with a Developer ID
identity and zipped. Then `scripts/verify-bundle` (with `--arch x86_64` for the
Intel build) checks the sealed app, including that no program in it needs a
newer macOS than that. See
[Graft/README.md](Graft/README.md), and [docs/network.md](docs/network.md) for
every host Graft and its tools contact, including what a release build
downloads.

## Disclaimer

Graft is not affiliated with, endorsed by, or sponsored by Apple Inc. Apple,
iPhone, iPad, App Store and macOS are trademarks of Apple Inc., used here only
to identify the products Graft works with.

## License

Graft.app is an aggregate of separate programs and libraries, each under its own license; no one license covers the app as a whole. Graft's own Python program (the graft command-line tool and the Python packages it runs, pymobiledevice3 among them) is distributed as a whole under GPL-3.0-or-later, while each package in it keeps its own license, so paramiko and pylzss stay LGPL. Graft's own source code is MIT. The other components keep their own licenses, among them AGPL-3.0 (ldid), APSL-2.0 (cctools), LGPL (libplist and a module inside ipatool), MPL-2.0 (a module inside ipatool), Apache-2.0, BSD and MIT. Unicorn is not part of Graft.app: the bundled ipatool downloads Unicorn 2.1.4 (GPL-2.0) from PyPI on first use, as upstream ipatool does, checked against the SHA-256 its source pins. Help › Licenses in the app lists every bundled component. Each release page carries `Graft-<version>-sources.tar.gz` beside the download: Graft's source, the source of everything in the app built from source and of every bundled package under a copyleft license, and `SOURCES.md`, which says how each bundled binary was built. See [LICENSE](LICENSE) and [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md).

## Support

If Graft is useful to you, you can support it at
[ko-fi.com/greenglasst](https://ko-fi.com/greenglasst), also from Help ›
Support Graft on Ko-fi or the footer of Settings in the app.

For questions, help, and testing new builds, join the
[Graft Discord](https://discord.gg/dnJTnu3X7X). Bugs are best reported as
[GitHub issues](https://github.com/GreenglassT/Graft/issues).
