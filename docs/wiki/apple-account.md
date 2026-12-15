# Your Apple Account

Graft works with a free Apple ID or a paid Apple Developer account, and
Settings can switch between the two later.

The first time it opens, Graft asks for your Apple account type: **Free
Apple ID** or **Paid Apple Developer account**.

## Free Apple ID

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

## Paid Apple Developer account

**Paid Apple Developer account.**

1. Choose your `.p12`.
2. Type its password (leave it empty if you set none).
3. Choose your provisioning profile.

Graft shows the team and the devices the profile covers before it sets
anything up. A connected iPhone or iPad the profile doesn't list gets
**Copy UDID** and **Open developer.apple.com** under its line, for
registering it there and making a profile that lists it (Graft never
registers devices). It keeps the password in your login keychain, never in a
file, and copies both files into its config folder.

## Switching later

The Account row in Settings switches between the two, with **Add a paid
account…** or **Switch to a free Apple ID…**, and keeps your apps, repos and
settings either way.

With a paid account, **Replace certificate and profile…** swaps in a new pair
when the old one expires, which happens every year.
