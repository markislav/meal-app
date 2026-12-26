# kJ Log

An offline-first iPhone meal tracker that works in kilojoules only. It handles
raw-to-cooked batch maths and takeaway modifications, and syncs Active Energy
and steps from Apple Health. See `CLAUDE.md` for the full spec.

## Run it on your iPhone

You need a Mac with Xcode 26 or later and an iPhone on iOS 18 or later.

1. Pull or clone the repo and open `kJLog.xcodeproj`. If it won't open, run
   `brew install xcodegen && xcodegen generate` to regenerate it from `project.yml`.
2. In **Signing & Capabilities** for the **kJLog** target, choose your team and
   give the app your own bundle ID (e.g. `com.yourname.kJLog`). The repo doesn't
   store a team ID or certificate.
3. Pick your iPhone and press **Cmd+R**. On first launch, allow Apple Health
   access so the app can read Active Energy and steps and save Dietary Energy.

Builds signed with a free Apple ID stop opening after 7 days. Run the app from
Xcode again to reinstall it. Installing over the old build keeps your log;
deleting the app first erases it. The app has no backup export or import
buttons yet.

## Changing the project

`kJLog.xcodeproj` is generated from `project.yml` and committed. After you
change `project.yml`, run `xcodegen generate` and commit both files. Settings
changed only in Xcode are lost the next time the project is regenerated.

CI (GitHub Actions → **iOS CI**) builds and tests every push to `main` and
also uploads a zip of the repo as the **kJLog-Xcode-Project** artifact.
