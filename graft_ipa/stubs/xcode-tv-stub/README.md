# The Apple TV stub project

A one-target tvOS app that Graft builds with the person's own Xcode and free
Apple ID. A free Apple ID can't make provisioning profiles through Apple's
API, but Xcode makes one when it builds an app. So Graft builds this stub
once per bundle ID, and Xcode makes a 7-day profile for that ID. Graft then
reads the profile out of the built app (`embedded.mobileprovision`) and signs
the real app with it. Graft never installs or runs the stub.

The project carries no team and no real bundle ID. Its only bundle ID is the
placeholder `com.example.stub`. Graft copies the folder into a temporary
folder and passes the team, the bundle ID and an entitlements file to
`xcodebuild` as build settings (`graft_ipa/xcode_tv/stub.py`).

## What's here

- `project.yml`: the project's description, for [XcodeGen](https://github.com/yonaskolb/XcodeGen).
- `Stub/StubApp.swift`: the app's only source.
- `Stub.xcodeproj`: generated from `project.yml`, and committed so that a
  person's Mac needs no XcodeGen.

## Regenerate the project

After you change `project.yml` or add a source file, run this in this folder:

```sh
xcodegen generate --spec project.yml
```

Then commit `project.yml` and `Stub.xcodeproj` together.
`tests/test_xcode_tv_stub.py` reads the committed `project.pbxproj` and fails
if it names a team or any bundle ID except `com.example.stub`.
