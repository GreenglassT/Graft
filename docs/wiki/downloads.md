# What Graft Downloads

When Graft goes online and what it downloads, including the one-time downloads on the first App Store action.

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
| At launch and once a day while Graft is open, and after a get, build, tweak update, update or change to an app's options or tweaks, or when a device connects or disconnects while an update waits for one (at most every 10 minutes), unless Settings › Updates › Check apps for updates automatically is off; and when you click Check for updates now | Apple's public iTunes lookup (one request per App Store country), and canister.me for attached tweaks that didn't come from one of your repos | Your apps' bundle IDs and your attached tweaks' package IDs, to see whether newer versions are out. No Apple ID. |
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
JIT's disk image for each device, from the device's chip ID. [What Graft connects to](../network.md)
lists every host, when, and what is sent.
