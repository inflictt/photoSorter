# PhotoSorter

A fast, native macOS wedding photo culler (SwiftUI + AppKit + ImageIO + Vision) designed for 5,000+ photos with zero-lag switching, real color-coded macOS Finder tags, grouped event folders, synced burst comparison, head-to-head Battle Mode ranking, and built-in Wi-Fi TV casting.

## Download (macOS 14+ · Apple Silicon)

Download the latest release directly from the **Releases** tab on GitHub:
- **`PhotoSorter-vX.Y.Z-macOS.dmg`** — open and drag **PhotoSorter.app** into **Applications**
- **`PhotoSorter-vX.Y.Z-macOS.zip`** — unzip and move **PhotoSorter.app** into **Applications**

### First Launch Note (macOS Gatekeeper)
Releases are ad-hoc signed (no paid Apple Developer notarization), so macOS may warn on first launch. To open it once:
- Right-click **PhotoSorter.app** → **Open** (or **System Settings → Privacy & Security → Open Anyway**), **or**
- Run in Terminal:
  ```bash
  xattr -dr com.apple.quarantine /Applications/PhotoSorter.app
  ```

## Layers (Synced to Color-Coded macOS Finder Tags)

| Key | Layer | Finder Color | Behavior |
| :--- | :--- | :--- | :--- |
| `A` / `1` | **Keep** | Green | Tags paired RAW+JPEG & advances |
| `2` | **Shortlist** | Blue | Promotes to Shortlist & advances |
| `3` | **Hero** | Purple | Promotes to Hero & advances |
| `S` | **Maybe** | Yellow | Tags Maybe & advances |
| `D` | **Reject** | Red | Tags Reject & advances |
| `X` | **Clear** | — | Removes app-managed tags (stays on photo) |
| `Cmd+Z` | **Undo** | — | Reverts last tag change & jumps back |

Unrelated user-assigned Finder tags are always preserved.

## Navigation & Views

- `←` / `→` or `K` / `J`: Previous / Next photo (`J` = next, `K` = previous so your right hand navigates while your left hand triages with `A`/`S`/`D`)
- `Space` / `Z`: 100% (1:1) zoom centered on detected faces or cursor (hold to peek, tap to toggle)
- `Tab`: Cycle between detected faces while zoomed
- `G`: Toggle **Grouped Grid View** (`Folder` / `Burst` / `Layer` / `Flat`) with collapsible section headers, progress bars, and multi-select batch tagging
- `C`: **Compare Mode** (2–4 shots with synchronized pan & zoom; auto-loads the current burst from Loupe view)
- `B`: **Battle Mode** (head-to-head A-vs-B Elo ranking to narrow big Keep pools, plus one-click **Promote Top N → Shortlist / Hero**)
- `I`: Toggle HUD overlay · `F`: Toggle Filmstrip · `?`: Shortcuts sheet
- **Export**: Fast APFS-clone copy by layer or Top `N` by Battle rank, plus safe move-to-Trash for Rejects

## Cast to TV (Wi-Fi / Android TV / Chromecast)

Click the **TV icon** in the top toolbar and toggle **Cast to TV (Wi-Fi)** ON (allow Local Network permission when prompted):
- **Chromecast / Android TV (e.g. iFFALCON):** Click **Open for Chrome Cast**, then in Chrome click `⋮` → **Cast** → pick your TV.
- **TV Browser directly:** Open the shown `http://<your-mac-ip>:8787/tv` URL on the TV browser.
- **Couch Voting Remote:** Enable **Allow couch voting from phones (`/remote`)** to let family vote Keep / Shortlist / Hero / Maybe / Reject or Battle winners from their phones.

## Build from Source

```bash
# Build release binary & bundle into build/PhotoSorter.app
./scripts/bundle.sh

# Package signed DMG + ZIP + SHA256SUMS.txt into dist/
./scripts/package_release.sh v1.0.0

# Launch
open build/PhotoSorter.app
```

> **Note for macOS 27 Command Line Tools:** `scripts/bundle.sh` automatically selects `MacOSX26.5.sdk` if `libSwiftUIMacros.dylib` is not present in CLT.

Run tests:

```bash
swift test
# On CLT 27.2 without Xcode:
SDKROOT=/Library/Developer/CommandLineTools/SDKs/MacOSX26.5.sdk \
  swift test -Xswiftc -plugin-path -Xswiftc /Library/Developer/CommandLineTools/usr/lib/swift/host/plugins/testing
```

## Publishing a New GitHub Release

Push any version tag starting with `v` and GitHub Actions (`.github/workflows/release.yml`) automatically runs tests, builds & signs `PhotoSorter.app`, creates `.dmg` + `.zip` + `SHA256SUMS.txt`, and publishes a GitHub Release:

```bash
git tag v1.0.0
git push origin main --tags
```

## Session Data

Per-folder resume state (last photo, active filter, grouping, Elo ratings) and preferences are stored cleanly in:
`~/Library/Application Support/PhotoSorter/`
No sidecar files are ever written into your photo folders.

## License

[MIT](LICENSE)
