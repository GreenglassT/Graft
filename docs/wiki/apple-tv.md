# Apple TV

Graft builds tvOS apps from an IPA and installs them on an Apple TV over
Wi-Fi, with a paid Apple Developer account, or with a free Apple ID through
your own Xcode ([Apple TV with a free Apple ID](#apple-tv-with-a-free-apple-id)).
No admin rights and no cable: an Apple TV 4K has no port.

## What you need

- **A paid Apple Developer account**, with an Apple Development
  certificate exported as a `.p12` (the same one that signs your iPhone
  apps). With a free Apple ID, you need Xcode instead: see
  [Apple TV with a free Apple ID](#apple-tv-with-a-free-apple-id).
- **A decrypted tvOS IPA.** Graft decrypts iPhone and iPad apps on this Mac,
  but a tvOS app doesn't run on a Mac, so Graft can't decrypt one. The App
  Store tabs stay iPhone and iPad; bring a decrypted IPA.
- **An Apple TV on tvOS 17 or later**, on the same network as this Mac.
- With a paid account, **a tvOS App Development profile** that includes the
  Apple TV, or an App Store Connect API key so Graft makes one (see below).

## Pair the Apple TV

1. On the Apple TV, open **Settings › Remotes and Devices › Remote App and
   Devices**, and keep that screen open.
2. In Graft, open **Settings › Apple TV** and choose **Add Apple TV…**.
   Graft looks for the TV on the network. With several waiting, choose one.
3. The TV shows a PIN. Type it in the sheet. Graft never fills it in.
4. Graft pairs, then reads the TV's name, model, tvOS version and Developer
   Mode. The TV appears in the sidebar with your other devices.

![Settings › Apple TV: "Install Apple TV apps on a TV paired over Wi-Fi." with Add Apple TV…, then Default Apple TV set to Ask each time, and the tvOS profile, a tvOS App Development profile's path, with Revert and Save under it.](img/apple-tv-settings.png "Settings › Apple TV, with an Apple TV paired.")

![The Add Apple TV sheet: "On the Apple TV, open Settings › Remotes and Devices › Remote App and Devices and leave it open. Keep this Mac on the same network.", then "Type the PIN shown on Living Room." above a PIN field, with Pair and Cancel.](img/apple-tv-pairing.png "Add Apple TV…, asking for the PIN the TV shows.")

The pairing is kept in Graft's own data folder, not shared with other tools.
**Forget this Apple TV…** on the TV's page removes it, after asking. A note
at the bottom of the window then says, for example, "Living Room forgotten",
and how to remove this Mac on the TV too: Settings › Remotes and Devices ›
Remote App and Devices.

In Terminal: `graft --pair-apple-tv`, then type the PIN when asked. It's read
as one line from the keyboard, never as an argument.

## The Apple TV's page

Choose the TV in the sidebar for its page: its tvOS version and "Wi-Fi"
under its name, its model, Developer Mode, whether your developer account has
it, its UDID, and the Apple TV apps Graft installed on it. **Copy UDID** and
**Forget this Apple TV…** are at the bottom.

A TV that's asleep, off, or on another network shows **Not reachable**, and
when Graft last reached it, with what to check: "Check that the Apple TV is
on the same network. An Apple TV in sleep may take a few seconds to
respond." Graft asks it again every half minute while its window is in
front, and whenever you open its page.

![Living Room's page: tvOS 26.1 · Wi-Fi under its name, then Model Apple TV 4K (3rd generation), Developer Mode On, Developer account Registered, its UDID, Apps from Graft · 1 with the Player app up to date, and Copy UDID and Forget this Apple TV….](img/apple-tv-page.png "An Apple TV's page.")

## The developer account

Graft never registers a device. A registration takes one of your developer
account's yearly device slots, and removing the device doesn't give it back,
so adding the Apple TV is yours to do. (With a free Apple ID, Xcode registers
it with your free team on the first build: see
[Apple TV with a free Apple ID](#apple-tv-with-a-free-apple-id).)

After pairing, the sheet shows the TV's UDID with a Copy button. With an App
Store Connect API key (Settings › Account and signing), Graft reads your
registered devices again for a TV new to it, and says whether your account
has it ("This Apple TV is registered in your developer account."); the TV's
page says so too. When it doesn't, or Graft can't tell, the sheet and the
page show the steps, under "Add this Apple TV to your developer account
(Graft never registers devices):", with **Copy UDID** and **Open
developer.apple.com**:

1. At developer.apple.com, **Devices › +**: register the Apple TV, choosing
   the platform that includes tvOS, with a name and its UDID.
2. With a key, turn on **Create the provisioning profile automatically** for
   the app, and Graft makes a tvOS App Development profile for the TV when it
   builds. That's all.
3. Without one, **Profiles › +**: choose **tvOS App Development**, your
   wildcard App ID, your Apple Development certificate and the Apple TV.
   Leave "Offline support" off. Name the profile, then choose **Generate**.
   Download it, and choose it as the tvOS profile in **Settings › Apple TV**,
   or with **Choose tvOS profile…** in the pairing sheet (or
   `graft --set-settings --signing-tvos-profile <path>`).
   An app can also have its own profile, in Edit App.

An iPhone profile doesn't sign for an Apple TV, and a tvOS profile doesn't
sign for an iPhone: the check before a build says which one it found.

## Add a tvOS app

Drop the IPA on Graft's window, or use **Add App › From IPA**, or **Add App ›
Manual** with the app's name and bundle ID and its IPA. Graft reads the
platform from the IPA (its Info.plist and its main binary) and makes it an
Apple TV app, delivered by Sideload. An encrypted tvOS IPA is refused. An app
sold for both iPhone and Apple TV comes as two IPAs, and becomes two Graft
apps; their IPAs are kept apart even when they share a bundle ID.

For a newer version, use **Replace IPA…** on the app's page, or drop the IPA
there: Graft keeps it for builds and builds again. The app's page says so:
"Apple TV apps build from a decrypted IPA. Drop or choose a newer IPA to
rebuild." Update all builds an Apple TV app when a newer IPA is added or one
of its options changed.

## Build and install

Build & Install works as for an iPhone, with the app's Apple TVs in its
device list. With one TV paired, it goes there; with several, choose one,
or set **Default Apple TV** in **Settings › Apple TV**. An iPhone app's
list never has an Apple TV: with only a TV around, its build card says
"Apple TVs install Apple TV apps only." Before it builds, Graft checks, in
this order:

1. the Apple TV answers;
2. Developer Mode is on (tvOS has no switch for it: pairing the TV with
   Xcode turns on its developer settings);
3. the profile is a tvOS profile;
4. it includes the TV and every bundle ID the build will have;
5. the app's minimum tvOS is at most the TV's.

The install uses the same upload and the same patience as an iPhone's: if
the TV stops answering mid-install, Graft says so and the next install
removes what was left on it.

## What isn't supported, and why

- **Tweaks.** They're built for iPhone and iPad, and don't load in an Apple
  TV app. Graft refuses them for a tvOS app.
- **App Store search, download and decryption** for tvOS apps (see above),
  so Edit App's Source group has no App Store parts for an Apple TV app: its
  version row is **IPA version**, the version of the IPA builds use, and
  empty means the newest IPA you added.
- **LiveContainer**: there's none for tvOS. Apple TV apps are Sideload only.
- **Edit App's icon, Remove the Apple Watch app, Show its Documents in Files
  and Strip supported devices**: they're iPhone and iPad options, and Edit
  App says "Not for Apple TV apps". A tvOS icon is a layered image stack,
  which Graft doesn't make.
- **Fakesign (for TrollStore)**, under Export options in Edit App:
  TrollStore installs iPhone and iPad apps only, so an Apple TV app's export
  isn't fakesigned.
- **Opening the app from the Mac**: it needs the TV's developer services
  and a developer disk image, which this version doesn't set up. Open it from
  the TV's Home screen.
- **Open with JIT**: it's for iPhone and iPad apps in this version.

## Apple TV with a free Apple ID

With a free Apple ID, Graft installs on an Apple TV through your own Xcode.
Xcode signs in to Apple with your Apple ID, makes the signing certificate
and a 7-day profile, and registers the TV with your free team. Graft does
the rest, as for a paid account. Graft reads Xcode and never changes it:
not `xcode-select`, not Xcode's settings, not your projects. It never asks
for your Apple ID password or a code, and runs nothing with admin rights.

You need:

- **Xcode 26 or later**, free from the Mac App Store (about 4 GB). The
  command line tools alone aren't enough. Graft finds Xcode under any name,
  in Applications or wherever Spotlight finds it, and with several, uses the
  newest that supports your TV.
- **Your Apple ID in Xcode**, in Xcode's Settings › Apple Accounts.
- **The Apple TV paired in Graft**, and in Xcode once.
- **A decrypted tvOS IPA**, as with a paid account.

### The checklist

**Settings › Apple TV** shows **Free Apple ID through Xcode**, with Ready or
Needs setup. Once it's ready, a line under it names the team Graft uses.
Until then, the checklist under it says what's left, one line per step, in
the order you can do them. A step done in Xcode has a link on its line that
opens Xcode or Xcode's page in the Mac App Store; choosing among several
free Apple IDs is a list on its line; and for pairing in Graft,
**Add Apple TV…** is the button on the same row. A step that waits on one
above it has an empty circle and still says what to do, dimmed. The steps
themselves are yours: a link only opens Xcode or its page.

The Apple TV is paired twice: Graft installs apps over its own pairing, and
Xcode makes the free profile over its own.

1. **Xcode installed.** "Install Xcode from the App Store." **Open App
   Store** opens Xcode's page.
2. **Xcode opened once.** "Open Xcode once and finish its setup." **Open
   Xcode**.
3. **A free Apple ID in Xcode.** "In Xcode, open Settings › Apple Accounts
   and add your Apple ID." With several free Apple IDs in Xcode, the step
   lists their team IDs: choose the one for Apple TV builds. With one, Graft
   uses it, with nothing to choose. Once it's done, the step names the team
   Graft uses, such as "Uses the free team ABCDE12345."
4. **The Apple TV paired in Graft:** **Add Apple TV…**. With several Apple
   TVs paired and none the default, it says "Choose a Default Apple TV in
   Settings › Apple TV."
5. **The Apple TV paired in Xcode.** In Xcode, choose **Product ›
   Destination › Manage Devices…**, select the Apple TV and click **Pair**,
   with the TV on Settings › Remotes and Devices › Remote App and Devices.
   In Xcode 26, pair it in Xcode's devices window. Graft checks this with
   the Xcode from steps 1 and 2, for the Apple TV from step 4, so the step
   waits until those are done. If Xcode's device tool times out or fails,
   the step says "Graft couldn't read Xcode's device list. Try again.", with
   **Try again** beside it, which checks again at once.
6. **Xcode supports this tvOS.** "Update Xcode to use this Apple TV." While
   it waits on a step above, it says "Checked once the rows above are done."

Graft checks again whenever its window comes forward, so after a step in
Xcode, come back to Graft. If a check fails, **Try again** shows beside
**Free Apple ID through Xcode**, with the reason under it. **Add Apple TV…**
opens before the checklist is done: its sheet shows the checklist above
pairing, where step 4 says "Pair it below." Pairing is the PIN on the TV, as
with a paid account. The Apple TV's page shows the checklist for that TV
where a paid account's has the developer-portal steps.

![The Add Apple TV sheet on a free Apple ID: Free Apple ID through Xcode, Needs setup, and its checklist. Xcode installed and A free Apple ID in Xcode, with "Uses the free team ABCDE12345.", are done. Xcode opened once, with Open Xcode, and The Apple TV paired in Graft, with "Pair it below.", are to do. The Apple TV paired in Xcode and Xcode supports this tvOS wait, dimmed, each saying what to do. Below, the pairing steps and "Looking for an Apple TV waiting to pair…", with Cancel.](img/apple-tv-free-add.png "Add Apple TV… on a free Apple ID, with the checklist above pairing.")

Apple TV controls wait for the steps that matter to each:

- **Default Apple TV** waits on steps 1 to 3, the ones about Xcode and your
  Apple ID, so you can choose a TV that's set up while another isn't. It
  stays on when step 4 asks you to choose one.
- An Apple TV IPA in **Add App** waits on steps 1 to 3, the ones about
  Xcode and your Apple ID.
- **Build & Install** of an Apple TV app waits on the steps for the TV it
  goes to: the one chosen on the app's page, else the default.
- **Reinstall…** in Builds waits on the steps for the TV the build went to.

While one waits, it says "Finish setting up Free Apple ID through Xcode in
Settings › Apple TV." Add App, the app's page and Builds, under its title,
have **Open Apple TV settings** beside it. When the TV is the one chosen on
the app's page, or the one a build went to, the line names it, such as
"Finish setting up Free Apple ID through Xcode for Example TV, on its
page.", and **Open Example TV's page** opens the page with that TV's
checklist. While Graft checks, they say "Checking Xcode…". A free Apple ID's
Settings › Apple TV has no tvOS profile: Xcode makes the profile.

In Terminal: `graft --xcode-tv-status` lists the steps, and
`graft --xcode-tv-team <team ID>` chooses among several free Apple IDs. With
every step done and one free Apple ID in Xcode, the status names its team and
the `--xcode-tv-team` command that saves it: builds need it saved.

After you switch to another free Apple ID's team, the next build or re-sign
of an app installs a second copy of it on the Apple TV, under the new team.
The old copy stops opening when its 7 days end, and you can delete it.

### Building

Build & Install works as for a paid account. The first build has Xcode
register the Apple TV with your free team. A free Apple ID comes with limits:

- **10 App IDs in any 7 days.** Each Apple TV app takes one, under its
  bundle ID with your team ID added, and each of its extensions one more.
  When its extensions need more than the week has left, Graft asks "Install
  without its extensions?", with the build's own message, and **Install
  without extensions** builds it again for the same TV without them. When
  the app's own doesn't fit, the message says the date one frees up. In
  Update apps, such a build says "Build & Install on the app's page can
  install it without its extensions."
- **Profiles last 7 days.** Graft signs the app again when one ends: see
  [Day 7](#day-7).
- **What a free Apple ID can't have**, such as push notifications or
  iCloud, is left out of the app, and the build says which.
- **An Apple TV takes only so many apps from a free Apple ID.** When it has
  as many as it allows, the install says so: remove one from the TV, then
  build again.

### Day 7

A free Apple ID's profile lasts 7 days, and Xcode makes a new one only after
the old one ends. The Apple TV's page shows when each app's ends, "Expires in
3 days", "Expires in 1 day" or "Expires today", with **Re-sign** beside it.
Once it ends, the app stops opening on the TV, and its line reads "Stopped
opening. Re-sign to fix." in amber, in place of its delivery status. Under
the apps: "Free profiles last 7 days. When one ends, Graft re-signs that app
the next time Graft is open and can reach the TV."

![Example TV's page on a free Apple ID: tvOS 27.0 · Wi-Fi, its model, Developer Mode On and its UDID, then Apps from Graft · 1 with Video, "Up to date" and "Expires in 3 days", Re-sign beside it, and "Free profiles last 7 days. When one ends, Graft re-signs that app the next time Graft is open and can reach the TV." Below, Free Apple ID through Xcode, Ready, with all six steps checked, then Copy UDID and Forget this Apple TV….](img/apple-tv-free-page.png "An Apple TV's page on a free Apple ID, with an app's expiry and Re-sign.")

- **Right after a profile ends, Graft re-signs the app on its own** while
  it's open, in the background too: it signs the app again through Xcode
  and installs it, for another 7 days. It looks every hour, and 2 minutes
  after a profile ends, and waits while a build or an update runs. When the
  TV doesn't answer, it tries again within the hour; when Graft is closed,
  the next time it's open. A failure shows on the app's row, never as an
  alert. An app you deleted from the TV is left alone: before it signs,
  Graft asks Xcode whether the TV still has the app, and if the TV doesn't,
  the app's row reads "Removed from this Apple TV. Re-sign to put it back."
  If Xcode can't say, Graft re-signs the app anyway.
- **Re-sign** does the same when you press it (it puts back an app removed
  from the TV, too), and says on the row why when it can't. It's off while
  Graft builds or updates. Before the profile ends, it keeps the same date,
  because Xcode hands back the same profile; it's still the fix for an app
  that stops opening early, after another tool made a new certificate for
  the same Apple ID.
- **"Xcode didn't make a new profile yet. Graft tries again within the
  hour."** Xcode can take a few minutes after the end to make one. Nothing
  is installed until it does.
- **Reinstall…** in Builds signs an app whose profile has ended again the
  same way, rather than install the old signing.

In Terminal: `graft --resign-tv <app>`.

### The same Apple ID as LiveContainer

If the free Apple ID in Xcode is the one that signs your LiveContainer (with
SideStore or AltStore), the row says "This Apple ID also signs
LiveContainer. A separate free Apple ID in Xcode keeps them from replacing
each other's certificates." Both keep working, but when either one makes a
new certificate, the other's apps can stop opening until they're signed
again. It's a warning, not a block.
