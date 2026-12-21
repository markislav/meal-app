# Open kJ Log in Xcode on your Mac

You need Xcode 26 or later. You don't need to install XcodeGen: CI generates the Xcode project for you.

1. **Download and unzip.** Open the latest successful **iOS CI** run on `main`
   (GitHub → Actions → iOS CI), download the **kJLog-Xcode-Project** artifact,
   and unzip it. Inside is a `kJLog` folder.
2. **Open the project.** Double-click `kJLog/kJLog.xcodeproj`.
3. **Sign and run.** Select the **kJLog** target → *Signing & Capabilities* →
   choose your personal team under **Team** (Automatic signing is already on).
   Pick your iPhone or a simulator, then press **Cmd+R**.

If Xcode says the bundle identifier `com.example.kJLog` is unavailable, change
it in the same tab to something unique to you, e.g. `com.<yourname>.kJLog`.

No team ID or certificate is stored in the repo, so Xcode always uses the Apple
ID you choose.

## Notes

- Builds signed with a free Apple ID stop opening after 7 days. To fix that,
  run it again from Xcode (Cmd+R). Installing over the existing app keeps its
  data. Deleting the app first erases it. The app has no backup export or
  import buttons yet.
- If you change `project.yml`, run `xcodegen generate` again
  (`brew install xcodegen`), or wait for CI to produce a new artifact. Edits
  made to the `.xcodeproj` in Xcode are not saved back to `project.yml`.
