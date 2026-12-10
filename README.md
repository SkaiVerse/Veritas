# Veritas for iPadOS

Veritas is a 100% offline, local-first iPadOS note-taking app engineered in native Swift, UIKit, and Metal with zero custom backends, zero paid Apple entitlements, and native `.ntb` / `.note` / `.pdf` import support.

## Key Features
- **Custom 240Hz Ink Engine (UIKit + Metal):** Raw `coalescedTouches` + transient `predictedTouches` overlay, One-Euro jitter filtering, Catmull-Rom cubic Bezier splines rendered as vector triangle strips, behind-ink offscreen MAX-blended Highlighter, Velocity + Force Fountain Pen, Tilt-Shaded Graphite Pencil, and Elliptical Calligraphy nibs.
- **Tactile Gestures & Tools:** Strict Apple Pencil palm rejection, Apple Pencil hover nib preview, barrel double-tap Pen/Eraser toggle, **two-finger tap Undo**, **three-finger tap Redo**, Partial/Whole Eraser, Hold-to-Snap geometric shapes + tap-and-hold flood fill, interactive Ruler, active-recall Tape strips, and inline Text Boxes (narrow margins + RTL support).
- **On-Device Handwriting Search:** Background Apple `Vision` (`VNRecognizeTextRequest` `.accurate`) + local SQLite FTS5 spatial bounding-box index (`unicode61`) with direct jump-and-highlight navigation.
- **Notability Archive Importer:** Native Pure-Swift FlatBuffer & legacy `Session.plist` importer supporting `.ntb` and `.note` files from the iPadOS Files app or Share Sheet.
- **Audio Ink Sync & Offline Transcription:** Record M4A lectures locally with tap-stroke playback seeking and optional on-device `SFSpeechRecognizer` transcription.
- **Sideloadly-Safe Files Backup:** Security-Scoped Bookmark folder picker to back up and restore your notes to iCloud Drive, Google Drive, OneDrive, or local storage via the iPadOS Files app without paid Apple Developer entitlements.

---

## How to Build the Unsigned `.ipa` (No Mac Needed)

### Option A: GitHub Actions (Recommended)
1. Push the contents of the `Veritas` folder to a GitHub repository.
2. In GitHub, open the **Actions** tab and click **"Build Unsigned IPA (Veritas)"** -> **Run workflow**.
3. Wait a few minutes for `macos-latest` to finish running `swift test` and building `Veritas.app`.
4. Under workflow artifacts at the bottom of the run summary:
   - **`Veritas-unsigned-ipa`**: contains `Veritas-unsigned.ipa` (on successful builds).
   - **`Veritas-build-log`**: contains `build.log` (always uploaded on every run, even if tests or compilation fail).

### Option B: Codemagic
1. Connect your repository in [Codemagic](https://codemagic.io).
2. Start a build using the included `codemagic.yaml` workflow (`veritas-unsigned-ipa`).
3. Under Codemagic build **Artifacts**:
   - `build/Veritas-unsigned.ipa` (when the build succeeds)
   - `build/build.log` (captured on every build, including failed builds)

---

## Installing on Your iPad with Sideloadly
1. Connect your iPad to your Windows PC (or enable Wi-Fi sideloading in Sideloadly).
2. Drag **`Veritas-unsigned.ipa`** into Sideloadly.
3. Enter your free Apple ID and click **Start**.
4. Once installed on your iPad, go to **Settings -> General -> VPN & Device Management** and tap **Trust** for your Apple ID certificate.

---

## Side-by-Side Ink Calibration HUD
Inside any note in Veritas, tap the **`...`** top-right menu (or open the secondary toolbar pill) and choose **Ink Calibration HUD**. You can open Veritas and Notability side-by-side in iPadOS Split View, adjust sliders live (Pressure Exponent, Min/Max Width Ratio, Velocity Weight, One-Euro Filter, End Taper, Predicted Touches), and tap **Copy Preset** to copy your exact numbers.

---

## App Logs & Crash Diagnostics
Veritas continuously records non-intrusive runtime breadcrumbs and fatal crash traces straight inside your iPad's **Files** app folder at **`On My iPad -> Veritas -> Logs -> Veritas-AppLog.txt`** (plus `Veritas-Crash-Last.txt` / `Veritas-Crash-History.txt`), so you can share it just like any document even if the app cannot finish launching. You can also open **Settings -> App Logs & Crash Info** inside Veritas and tap **Share Log File** (or **Copy All**).
