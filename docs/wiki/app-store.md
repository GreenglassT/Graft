# App Store Downloads

Once you've signed in and set up decryption, Graft downloads and decrypts the
apps your Apple ID owns or can get for free.

Graft downloads the App Store's IPA with ipatool and decrypts it with
UnfairPlay, both inside Graft.app. It only downloads apps your Apple ID
already owns, or free ones it gets for that Apple ID; a paid app is bought in
the App Store, never by Graft. Everything happens on your own Mac, for your
own devices.

There are two one-time steps, both in Settings › App Store:
[Sign in](#sign-in) and [Set up decryption](#set-up-decryption).

Settings is the last item in the sidebar, under Activity. It's a page in
Graft's window, not a window of its own, and Graft › Settings… (⌘,) opens it
too.

## Sign in

1. Click **Sign in…**.
2. Type your Apple ID (email or phone) and password.
3. Type the 6-digit code if Apple asks for one (it doesn't always).

About signing in:
- Graft types your Apple ID, password and code into the bundled ipatool's own
  prompts. They go only to
  Apple, through that ipatool. Graft never saves them, and never puts them on
  a command line, in the environment or in a log.
- ipatool, which comes with Graft, keeps your sign-in, including your
  password, in your login keychain, as it does when you use it on its own.
- The first App Store action on a Mac (usually the first sign-in) downloads
  ipatool's App Store components (about 320 MB) and its Unicorn emulator, and
  can take several minutes. Later ones take under a minute. See
  [What Graft Downloads](downloads.md).
- If you signed in with your own ipatool, the sheet says so first: "This signs
  out any ipatool installed separately. That ipatool needs to sign in again in
  Terminal."

While you're signed in, **Sign in again…** sits beside **Sign out**. Use it
when Apple has ended the session: a get then says so, and names the button.
**Sign out** signs ipatool out.

## Set up decryption

1. Install any free iPhone or iPad app from the Mac App Store (only an Apple
   silicon Mac can), signed in there with **the same Apple ID** you use in
   Graft, and open it once.
2. Click **Set up decryption…**, beside Decrypt downloads. In the sheet,
   choose that app (the first one is already chosen) and click **Set up
   decryption…** again. Graft then explains what will happen. Open the app
   once first (the sheet's **Open <app>** button does it): macOS sometimes
   clears the App Store state UnfairPlay reads, and opening the app writes it
   again. Then click **Continue**.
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

## Get an app

On the app's page, **Get latest from App Store** downloads, decrypts and
keeps the App Store's latest version for builds. **Stop** cancels it and
deletes the download. If that version is already downloaded, by Get latest, a
drop or a dump, nothing is downloaded and the page says so (a copy from Get
an older version doesn't count). **Get again**, in the ⋯ menu beside Save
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

## Get an older version

When a new version breaks a tweak, you can go back to one that worked.
**Get an older version…**, in the ⋯ menu on the app's page, lists the
versions the App Store still has for your Apple ID, newest first, with each
one's date. Graft reads ten at a time, and **Show more** reads the next ten.
Click **Get** on one, and Graft downloads, decrypts and keeps it as Get latest
does.

![The Get an older version sheet for Photos: "Only versions Apple still offers this Apple ID. Old versions may not run. Downloading one holds the app at that version until you choose Get latest from App Store.", then 1.4.0 down to 1.0.0 with their dates, two builds of 1.2.0, and 1.2.0 (build 1 of 2) in use and downloaded.](img/versions-held.png "Get an older version, with the app held at 1.2.0 (build 1 of 2).")

Graft then holds the app at that version: its builds use it, and the page
shows a "Held at 1.2.0" chip by the version, with "App Store: 1.4.0
available". **Get latest from App Store** ends the hold and gets the newest
version again. The hold is the app's App Store version, which Edit App's
Source group also shows. A version set there is a hold too; Get latest sets
it back to Latest.

![The IPA section for a held app: 1.2.0 with the chip Held at 1.2.0 (build 1 of 2), and under it 86.2 MB · App Store: 1.4.0 available.](img/held-line.png "An app held at an older build.")

- Only apps your Apple ID has. If it doesn't have the app yet, get it first.
- Apple doesn't serve every old version. One it won't describe or hand over
  says so, and you can choose another.
- The App Store sometimes has more than one build with the same version
  number. Graft numbers them from the oldest, so "1.2.0 (build 1 of 2)" is the
  older and "1.2.0 (build 2 of 2)" the newer, and hovering over one says which
  it is. Show more renumbers them when it finds an older one.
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

In Terminal, `graft --appstore-versions --app example` lists the versions
with their ids, and `graft --appstore-get --app example --version-id <id>`
gets one and holds the app at it; see [App Store](cli-reference.md#app-store)
in the CLI Reference.

## Privacy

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

## Decrypts UnfairPlay can't verify

UnfairPlay checks the decrypted pages against Apple's own hashes. If it can't
(some older apps), Graft refuses the IPA and offers **Use anyway…**, which
says what that risks, then runs the same get or drop again. If such an app
crashes at launch, the decrypt is the likely cause.
