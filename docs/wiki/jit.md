# Open Apps with JIT

Open with JIT opens an app on your iPhone or iPad with JIT on, from your Mac
over the USB cable, for apps such as emulators and virtual machines.

Some apps run much faster with JIT (just-in-time compilation), and iOS gives
an app JIT only while a debugger is attached to it. Open with JIT attaches
one from your Mac, gives the app the JIT memory it asks for, and lets go when
the app is done. Nothing is left running on the device, and nothing is
installed on it except Apple's developer disk image, which debugging needs.

## Which devices it helps

On recent devices, iOS gives JIT only to apps built to ask for it. Whether an
app must ask depends on the device and its iOS:

| Device | iOS 17.4 to 18 | iOS 26.0 to 26.5 | Later iOS 26 | iOS 27 |
|---|---|---|---|---|
| iPhone 13 and later, iPhone SE (3rd generation) | No | Must ask | Must ask | Must ask |
| iPads with an M2, A16, A17 Pro or later chip, except the 11-inch iPad Pro with M2 | No | Must ask | Must ask | Must ask |
| iPad mini (6th generation), 11-inch iPad Pro with M2 | No | Can't tell | Can't tell | Must ask |
| iPhone 12 and earlier, iPads with an A14, M1 or earlier chip | No | No | Can't tell | Must ask |

On iOS 27, Graft can't tell for the iPad Pros with an A12Z chip, the 11-inch
(2nd generation) and the 12.9-inch (4th generation). The device's page in
Graft says which applies to yours. iOS before 17.4 isn't supported, and Graft
hasn't been tested on iOS 27 yet: it tries all the same, and says whether it
worked.

- **No:** any app Graft installed for debugging gets JIT. Graft opens it,
  attaches, and lets go at once. The app keeps JIT until it closes.
- **Must ask:** only apps built to ask for JIT get it, and most apps aren't.
  Graft opens the app and waits while you use it, and answers when the app
  asks. An app that wasn't built to ask opens as usual, without JIT.
- **Can't tell:** Graft waits, as if the app must ask. An app that doesn't
  need to ask has JIT while Graft waits: press **Stop** when you're done with
  it.

While Graft waits, it keeps this Mac from going to sleep when idle.

Apps ask for JIT in one of two ways. Graft has been tested on a device with
one of them so far. For an app that uses the other, the sheet says Graft
hasn't been tested with it yet, and Graft answers it all the same.

## What you need

- iOS 17.4 or later, and Developer Mode on (Settings › Privacy & Security ›
  Developer Mode).
- The iPhone or iPad connected to this Mac with a USB cable, unlocked, and
  trusting this Mac. Open with JIT works over a USB cable only, not Wi-Fi.
- An app Graft installed, signed for debugging:
  - A Sideload app signed with a development profile. The profiles Graft
    makes with your App Store Connect key are development profiles.
  - An app in LiveContainer, when LiveContainer itself is signed for
    debugging.

## Where Open with JIT shows

Graft checks the app on the device a build of it goes to, the one on the
app's bar: when you select the app, when that device changes or moves between
the cable and Wi-Fi, when a build ends, and when Open with JIT ends. It
doesn't check a device while an app is open with JIT on it. The check reads
the device and changes nothing on it.

- **Open with JIT** sits in the app's header, beside **Edit…**, when there's
  a reason to think the app can use JIT there: the device doesn't need apps
  to ask, the app's code asks in a way Graft has been tested with, or the app
  has opened with JIT on that device before.
- Otherwise, it's **Open with JIT…** in **Build options**.

When it can't run now, it's grayed out, and its tooltip says why: the device
isn't on a USB cable, Graft can't read it, its iOS is too old, the app isn't
on it yet, the app (or LiveContainer) wasn't signed for debugging, Graft is
already opening an app with JIT, Graft is removing the developer disk image
from that device, or the app is building.

- For a device on the cable that Graft can't read, the tooltip says what to
  do: "Graft can't read …", then, for example, "Unlock it, then try again."
- Graft opens one app with JIT at a time, on any device. While one is open,
  Open with JIT waits for every app, and its tooltip names the one that's
  open: "Graft is already opening … with JIT on …. Stop it first; Graft
  opens one app with JIT at a time."

## Open an app Graft installed

1. Select the app, with its device on the app's bar.
2. Press **Open with JIT** in the app's header, or **Open with JIT…** in
   **Build options**.
3. Read what the sheet says will happen, then press **Open with JIT**. Graft
   closes the app if it's open (unsaved work in it is lost), then opens it.
4. On a device where apps must ask, start what needs JIT in the app, such as
   a game or a virtual machine. Keep the device connected until Graft says
   JIT is on.

If the app has a setting for how it gets JIT, choose the one that waits for a
debugger.

![The Open Example with JIT sheet for iPhone 15 Pro: Example asks for JIT when it needs it, Graft closes Example if it's open, choose the setting that waits for a debugger, and the first time's note about the developer disk image, with Cancel and Open with JIT.](img/open-with-jit.png "Open with JIT for an example app, before it starts, on an iPhone where apps must ask.")

## Open an app in LiveContainer

For an app in LiveContainer, Graft uses LiveContainer's multitask mode.

1. In LiveContainer on your device, touch and hold the app, tap **Settings**,
   and set **Multitask** to **Yes**.
2. If the app is already open in LiveContainer, close it first: swipe it
   away in the App Switcher.
3. In Graft, press **Open with JIT** for the app, then **Start Watching**.
4. When Graft says it's watching ("Tap … in LiveContainer now"), tap the app
   in LiveContainer. Graft finds it within a second or two and attaches.

![The Open Sample with JIT in LiveContainer sheet: set Multitask to Yes for Sample in LiveContainer on iPhone 15 Pro, close Sample first if it's already open, press Start Watching and tap Sample once Graft is watching, then the notes on the app's JIT setting, the developer disk image and another JIT tool, with Cancel and Start Watching.](img/open-with-jit-livecontainer.png "Open with JIT for an example app in LiveContainer.")

Don't tap the app before Graft says it's watching. Graft first connects to
the device, and the first time, sets up the disk image; it misses a tap made
before then. If nothing starts within 2 minutes, Graft stops watching.

Graft attaches only to the app as it starts, while Graft is watching.
LiveContainer brings an app that's already open forward without starting it
again, which is why step 2 closes it. If another JIT tool opens when you tap
the app, go back to LiveContainer.

## While it runs

The sheet shows one line at a time: connecting, the disk image, opening the
app, waiting for it to ask, and JIT on. VoiceOver says when to tap an app in
LiveContainer, when Graft starts waiting, when JIT is on, and how it ended.

- **Hide** puts the sheet away. The app's pane then shows one line, with
  **Show** and **Stop**, and the device's page shows it too, with **Stop**.
- **Stop** lets go of the app. While Graft waits for the app to ask, Stop
  asks first, "Stop waiting?": if the app asks for JIT after Graft lets go,
  it closes.
- Build & Install, Update & Install, Install Update and Re-install of that
  app, and Update All when it would update that app, wait while it's open
  with JIT, because an install would close it. Their tooltip says "Graft is
  opening … with JIT. Stop it first; an install would close it.", and the
  Builds pane's menu says **Re-install… (stop Open with JIT first)**.
- If you quit Graft while an app is open with JIT, Graft asks first, then
  lets go of the app. If Graft is closed some other way while it waits, it
  still lets go.
- If the cable comes out, Graft notices within a few seconds and says what
  to do.

## The developer disk image

The first time after the device restarts, Graft sets up Apple's developer
disk image on it. Graft downloads the disk image from GitHub once (about
18 MB) and keeps it on this Mac. Apple then approves it for your device, so
this Mac needs to be online.

It stays on the device until the device restarts. On iOS 27, it stays until
you remove it: the device's page has **Remove** for a disk image Graft set
up, and says when: "Graft set up this disk image on …. If Xcode or another
tool uses it too, that tool sets it up again when it needs it." The device
reports nothing that tells one setup of the disk image from another, so
Graft goes by its own record of setting it up on that device, and the
version the device reports for it. If Graft has no record of it, or the
device reports another version, Graft can't tell whether it's the one Graft
set up: it leaves it, and doesn't offer Remove. While Graft removes it, Open
with JIT waits on that device: "Graft is removing the developer disk image
from …. Wait for it to finish."

On iOS 27, if another tool's disk image is installed on the device and not in
use, Graft leaves it alone, and asks you to remove it with that tool.

On iOS 17.4 or later, once you have an app in Graft, the device's page has a
**JIT** section. It says whether the disk image is on the device, or
"Developer disk image: Graft couldn't read it on this iPhone." (or iPad), and
whether apps on it must ask for JIT.

## What goes over the network

- GitHub, once per disk image version: the disk image's download, which
  Graft checks against the copy it expects.
- Apple, each time the device needs the disk image approved. Before iOS 27,
  Apple receives the device's chip ID and ECID (together they make up its
  UDID on recent devices), two one-time numbers, its board and
  security-domain IDs and security settings, and the disk image's checksums.
  On iOS 27, Apple receives the device's chip ID and UDID (which includes
  its ECID), a one-time number, and the disk image's checksums and version.
  Graft never follows a redirect there, so a network's sign-in page can't
  send the request on.

See [What Graft connects to](../network.md).

## In Terminal

`graft --jit --app example` opens an app with JIT, and `graft --jit-check`
says whether a device and an app are ready, changing nothing on the device.
[Open with JIT](cli-reference.md#open-with-jit) in the CLI Reference lists
them all.

## When something goes wrong

| Message | What to do |
|---|---|
| Open with JIT needs … connected with a USB cable | Plug it in with a cable, then try again. Open with JIT works over a USB cable only. |
| Graft can't read … (Open with JIT's tooltip), or Graft couldn't connect to … | The device is on the cable, but locked or not trusting this Mac. Unlock it, and tap Trust if it asks. If you tapped Don't Trust, unplug it and plug it back in, then tap Trust. |
| … has iOS …; JIT from Graft needs iOS 17.4 or later | Update the device in Settings › General › Software Update. |
| Developer Mode is off on … | Turn on Developer Mode in Settings › Privacy & Security › Developer Mode, then confirm after the device restarts. |
| … is still held by an earlier debugging session | Close the app in the App Switcher and open it again (for an app in LiveContainer, close LiveContainer), then try again. This happens after the cable came out while Graft was attached. If another debugger on this Mac is attached to the app, quit that first. |
| The connection to … dropped while Graft was opening … with JIT | Reconnect the cable, close the app in the App Switcher, and open it with JIT again. |
| … closed before it asked for JIT | If it closed as soon as it opened, it may not support JIT on that device, or its JIT setting may need to be the one that waits for a debugger. |
| … didn't start in LiveContainer within 2 minutes | Set Multitask to Yes for the app in LiveContainer, close it there if it was open, then try again, and tap it when Graft says it's watching. |
| Graft couldn't reach Apple to approve the developer disk image for … | Connect this Mac to the internet. Apple approves the disk image for each device after the device restarts. |
| Apple's approval server sent an answer Graft can't read | If this Mac is on a network with a sign-in page, such as a hotel's or a café's, sign in first, then try again. |
| Graft couldn't download Apple's developer disk image | Check that this Mac is online, then try again. |
| … has a developer disk image installed that Graft didn't set up, and it isn't in use | Another tool set it up, so Graft leaves it alone. Remove it with the tool that set it up, then try again. |
| … can't use JIT: it wasn't signed for debugging | Sign it with a development profile in Edit App (or let Graft make the profile), then Build & Install. |
| LiveContainer can't use JIT: it wasn't signed for debugging | Install LiveContainer again with Set Up LiveContainer…, then try again. |
| Graft is already opening an app with JIT on … (or setting up, or removing, the developer disk image) | Another Open with JIT, or a setup or removal of the disk image, is running on that device, perhaps in Terminal. Wait for it to finish, then try again. An Open with JIT stops with Stop in Graft, or Ctrl-C in Terminal. |
