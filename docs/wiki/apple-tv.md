# Apple TV

Graft builds tvOS apps from an IPA and installs them on an Apple TV over
Wi-Fi, with a paid Apple Developer account. No Xcode, no admin
rights and no cable: an Apple TV 4K has no port.

## What you need

- **A paid Apple Developer account**, with an Apple Development
  certificate exported as a `.p12` (the same one that signs your iPhone
  apps). A free Apple ID doesn't sign for an Apple TV in this version.
- **A decrypted tvOS IPA.** Graft decrypts iPhone and iPad apps on this Mac,
  but a tvOS app doesn't run on a Mac, so Graft can't decrypt one. The App
  Store tabs stay iPhone and iPad; bring a decrypted IPA.
- **An Apple TV on tvOS 17 or later**, on the same network as this Mac.
- **A tvOS App Development profile** that includes the Apple TV, or an App
  Store Connect API key so Graft makes one (see below).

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
so adding the Apple TV is yours to do.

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
- **A free Apple ID**: this version signs with a paid account's
  certificate and profiles; signing with a free Apple ID is planned
  separately.
