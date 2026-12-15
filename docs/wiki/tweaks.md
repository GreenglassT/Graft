# Tweaks

Tweaks from Canister or an APT repository go into your tweaks library, and from
there you attach them to an app.

1. Find tweaks under **Canister** or in your **Repos**.
2. Download them into **Tweaks**.
3. Click **Attach…** beside Tweaks on the app's page.

A `.deb` or `.dylib` you already have goes in too: **Add tweak file…** in
Tweaks, or drop it on the list.

## Canister, Repos and Tweaks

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

Updating an app (**Update…** on its page, or `graft --update`) also
updates every tweak it uses that has a newer build from where it came from,
once for all the apps that share it. While an update of an app runs, the **Update** button in Tweaks for
the tweaks that app uses waits until it's done. See
[Updating your apps](building-and-delivery.md#updating-your-apps).

![The Tweaks page: Filter tweaks, Unused only, Add tweak file…, Show in Finder, Check for updates and Refresh, then three example tweaks with their versions, file names and sizes, two attached to Photos and one Not attached to any app.](img/tweaks-pane.png "The Tweaks page, listing the library.")

## Shared libraries

cyan bundles ElleKit as CydiaSubstrate and adds a few common frameworks when a
tweak links them, but not every shared library a tweak may link against
(color or settings libraries, for example).

If a build fails with `Library not loaded: @rpath/libexample.dylib`, put a
sandbox-compatible copy of that library in the tweaks folder and attach it to
the app, as you would a `.deb`.

## Rootless tweaks only

Tweaks built for RootHide depend on `libroothide.dylib`, which doesn't exist
outside a jailbreak. Use the rootless build from the developer's own
repository or releases.
