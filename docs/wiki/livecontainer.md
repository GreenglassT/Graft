# LiveContainer

Graft delivers builds to the LiveContainer already on your device, and with a
paid account it can install and update one itself.

If LiveContainer is already on the device through SideStore, AltStore,
iloader or Impactor, Graft uses it as it is. With a paid account Graft can
also install and update LiveContainer itself, signed with your certificate so
that guest apps keep their logins.

## The device's LiveContainer line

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

![iPhone 15 Pro's page: the Default chip, iOS 26.1 · USB with Copy UDID after it, and Refresh; Storage, Battery and Developer Mode On; Apps from Graft · 5, each with its status; the LiveContainer line, LiveContainer 3.4.0 · up to date, with Set up LiveContainer…, the button's name when LiveContainer is up to date, and a ⋯ menu; and Installed apps, with List apps.](img/device-page.png "A device's page, with its LiveContainer line.")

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

![The Set up LiveContainer sheet for iPad mini: the intro, Set up as the filled button, Developer Mode: On and Options (folded), then the four steps in LiveContainer on the device, with Certificate imported under the first.](img/set-up-livecontainer.png "Set up LiveContainer, with the steps left on the device.")

## Side-by-side LiveContainers

Up to three LiveContainers can be installed side by side, as
`com.kdt.livecontainer.<TEAM>` (the primary), `com.kdt.LiveContainer2.<TEAM>`
and `com.kdt.LiveContainer3.<TEAM>`.

Every installer names them this way, with its team ID, so Graft finds them on
the device by bundle ID: a ten-character team ID after the name, whatever team
it is, in any letter case. A free Apple ID needs no team ID in the config.

System apps count too, so a LiveContainer that TrollStore or a jailbreak
installed (often as plain `com.kdt.livecontainer`) is found, and so is one an
on-device re-signer gave some other suffix.

## Which one a build delivers to

In this order:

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
guess.

A build finds out before it injects anything: the delivery's target, and
whether its `<app>.ipa` name is free there, are checked ahead of cyan. The
sidebar names the LiveContainer a delivery would use, found the same way.

## Installing LiveContainer from Graft

Installing LiveContainer needs an App Store Connect API key (Settings ›
Account and signing › App Store Connect key) to download profiles. It also needs the App IDs above (plus the
primary's extensions) registered at developer.apple.com with the App Groups
capability and the group `group.com.SideStore.SideStore.<TEAM>` assigned.
App groups can't be assigned through the API; if one is missing, the error
names the App ID.

On a device where AltStore or SideStore manages LiveContainer, Graft won't
install over it, because replacing those copies would break every guest app
signed through them. Update through AltStore or SideStore instead.

## Copy certificate only

**Copy certificate only** is for a LiveContainer Graft installed: it has
no AltStore to take a certificate from, and its JIT-less mode needs one.
Import it in LiveContainer's Settings, then check **Certificate imported** in
the sheet, or click **Remove certificate** on the device's page.
Until then the certificate sits where guest apps can read it.

## What LiveContainer uses from an app's Info.plist

An app in LiveContainer runs inside LiveContainer. The app itself reads its
own Info.plist, so a version or an Info.plist key the app reads for itself
works. But iOS reads most settings that change how it treats an app from
LiveContainer's own Info.plist: full screen on iPad, Game Mode and the Files
app. And LiveContainer never checks an app's minimum iOS. For a
LiveContainer app, Edit App tags those options ("no effect in
LiveContainer"), or turns off their entries in Add key, and says why (see
[Advanced options](building-and-delivery.md#advanced-options)).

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

## Files in LiveContainer's Documents

Graft never deletes or replaces a file in LiveContainer's Documents unless
it knows the file is its own: a delivery record for that device and that
LiveContainer, or, with no record (after a state reset, say), the file's
SHA-256 matching one of that app's archived builds.
- Remove certificate and IPAs… removes only the IPAs Graft's deliveries
  recorded and a certificate it recorded copying, and retires those records,
  so a file you later put there under the same name is yours.
- An `AppleDevelopment.p12` with no record (one you put there yourself) is
  reported and left in place. Copying the certificate to the device replaces
  it only when its bytes are your configured `.p12`.
- A build whose IPA name (`<app>.ipa`) is already taken by a file that isn't
  Graft's stops instead of overwriting it. Rename or remove that file in the
  Files app, then build again. A new delivery of Graft's own earlier file
  replaces it.
