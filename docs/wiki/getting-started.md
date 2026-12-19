# Getting Started

Install Graft and check what it needs. Each of the five steps to installing an
app has its own page.

![Graft's main window with five example apps in the sidebar and Clips' page open. Clips has no IPA yet, so its status line says "Needs an IPA: drop one below or use Get latest from App Store." and Get latest from App Store is the filled button.](img/getting-started-main.png "The main window: apps in the sidebar, the selected app's page on the right.")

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
too (see [Decrypt on a jailbroken device](getting-an-ipa.md#decrypt-on-a-jailbroken-device)).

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
  same network with Wi-Fi sync turned on.
- **An Apple account,** of one of two kinds. The first run asks which you
  have, and Settings switches later.
  - A **free Apple ID**, with LiveContainer on the device. Graft builds
    unsigned IPAs and delivers them to LiveContainer, which signs them when
    you import them. Graft signs nothing itself on this account, except an
    Apple TV app, which it signs with the certificate your own Xcode makes
    (see [Apple TV with a free Apple ID](apple-tv.md#apple-tv-with-a-free-apple-id)).
  - A **paid Apple Developer account**, with a development
    certificate exported as a `.p12` and a provisioning profile (a wildcard
    profile is simplest) that includes your device.

### What each feature needs

| To | You need |
|---|---|
| Build and deliver to LiveContainer | LiveContainer on the device. With a free Apple ID, install it with SideStore, AltStore, iloader or Impactor, which also refresh it every 7 days. |
| Install an app as a standalone app (Sideload) | A paid membership, its `.p12` and a profile that includes the device. |
| Install on an Apple TV | A paid membership, its `.p12` and a tvOS profile that includes the TV. Or a free Apple ID in Xcode 26 or later, with the TV paired in Xcode (see [Apple TV with a free Apple ID](apple-tv.md#apple-tv-with-a-free-apple-id)). |
| Install or update LiveContainer from Graft | A paid membership and an App Store Connect API key, set up in Settings › Account and signing. |
| Make each app's provisioning profile automatically | A paid membership and an App Store Connect API key, set up in Settings › Account and signing. |
| Search the App Store | Nothing. No Apple ID is involved. |
| Download from the App Store | A Mac with Apple silicon, and an Apple ID signed in in Graft. Any Apple ID works, free or paid; it's separate from the account above. The app must be one that Apple ID owns, or a free one Graft can get for it. |
| Decrypt App Store downloads | A Mac with Apple silicon, and an iPhone or iPad app installed on it from the Mac App Store, with the same Apple ID, and opened once. Any free one will do. |
| Dump from a jailbroken device | A jailbroken iPhone or iPad with OpenSSH and frida-server 16, connected by USB. Nothing to install on this Mac (see [Decrypt on a jailbroken device](getting-an-ipa.md#decrypt-on-a-jailbroken-device)). |
| Run a build on this Mac | A Mac with Apple silicon, and [PlayCover](https://github.com/PlayCover/PlayCover/releases), a free app you install yourself. Graft doesn't include it. |

## The five steps

Each step has its own page:

1. [Set up your Apple account](apple-account.md)
2. [Add an app](adding-apps.md)
3. [Give it a decrypted IPA](getting-an-ipa.md)
4. [Attach tweaks](tweaks.md)
5. [Build and install](building-and-delivery.md)

After that, Graft checks your apps for updates at launch and once a day while
it's open. An app with something to update shows an Update chip in the
sidebar; see [Updating your apps](building-and-delivery.md#updating-your-apps).
