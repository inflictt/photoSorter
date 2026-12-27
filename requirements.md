# Product Requirements Document (PRD): Native macOS High-Speed Wedding Photo Culler

## 1. Objective
Build a lightweight, ultra-fast, native macOS application (Swift + SwiftUI + AppKit) designed to rapidly review, compare, and cull 5,000+ wedding photos from a local folder. The app must prioritize zero-latency image switching, one-handed keyboard triage, and native macOS Finder Tag integration so all decisions persist directly in the macOS file system.

## 2. Core Workflow & Keyboard-First Triage
- **Folder Selection:** Open any local folder (with an optional toggle to include subfolders).
- **Single-Key Triage + Auto-Advance:** Pressing a decision key immediately writes a native macOS Finder Tag to the file and automatically advances to the next photo:
  - `A` → **Keep** (Applies Green Finder Tag: `Keep`)
  - `S` → **Maybe / Review Later** (Applies Yellow Finder Tag: `Maybe`)
  - `D` → **Reject** (Applies Red Finder Tag: `Reject`)
  - `X` → **Clear Tag** (Removes app-assigned tags without advancing)
  - `Cmd + Z` → **Undo** (Reverts the last tag change and jumps back to that photo)
- **Navigation:**
  - `Left / Right Arrows` (or `J / K`): Previous / Next photo.
  - `Space` or `Z`: Instant 100% (1:1 pixel) zoom centered on the cursor or detected faces to check for closed eyes and focus sharpness. Hold to peek, release to snap back (or tap to toggle).
  - `G`: Toggle between **Single Loupe View** and **Grid View** for jumping across wedding events or batch-selecting bursts.

## 3. Native macOS Finder Tag Integration
- Read and write tags directly using macOS file system metadata (`URLResourceKey.tagNamesKey` / `NSURLTagNamesKey`).
- Tags must be immediately visible in macOS Finder, Spotlight, and Smart Folders.
- **Non-Destructive:** Never delete or move files during the culling pass.
- **RAW + JPEG Pairing:** Automatically detect paired files with the same basename (e.g., `DSC0123.JPG` + `DSC0123.ARW`). Display them as a single photo in the UI, and apply/remove Finder Tags to **both** files simultaneously.

## 4. Performance & Scale Architecture (5,000+ Photos)
- **Zero-Lag Pre-fetching:** Maintain an in-memory LRU cache (`NSCache`) that asynchronously pre-decodes the next 8–10 images and retains the previous 4–5 images.
- **Instant RAW Previews:** For RAW formats (`.ARW`, `.CR3`, `.NEF`, `.RAF`, `.DNG`), extract and render the embedded full-size JPEG preview via `CGImageSource` instead of running a slow full RAW decode.
- **Memory Safety:** Cap RAM usage gracefully and downsample display buffers to the active MacBook screen resolution (Retina-aware) unless the user triggers 100% zoom.
- **Background Indexing:** Load the first image immediately while indexing the rest of the 5,000+ folder and generating filmstrip thumbnails in the background.

## 5. Smart Culling Features (Built for Large Wedding Sets)
- **Side-by-Side Compare Mode (`C`):** Select 2 to 4 consecutive burst shots to view side-by-side with **synchronized pan and zoom**—essential for picking the one shot where nobody blinked.
- **Filter & Multi-Pass Workflow:** Top-bar quick filters so the user can do multiple passes:
  - `All` | `Untagged` (pick up exactly where you left off) | `Keep` | `Maybe` | `Reject`
- **Session Persistence:** Automatically remember the last viewed photo, scroll position, and active filter per folder so the user can close the app and resume across multiple days.
- **Minimal HUD & Progress Bar:** Show a clean, toggleable overlay (`I` key) with:
  - Progress counter & percentage (e.g., `1,420 / 5,380 • 26%`)
  - Live tally of Keeps / Maybes / Rejects
  - Essential EXIF only (filename, timestamp, aperture/shutter/ISO)
- **Post-Culling Export Utility:** A dedicated "Finish & Export" modal once culling is complete, offering safe batch actions:
  - Copy all `Keep` photos to a new destination folder.
  - Move all `Reject` photos to macOS Trash (with confirmation).

## 6. Technical Stack & Constraints
- **Language & Frameworks:** Swift 5.9+, SwiftUI for layout/HUD, AppKit (`NSViewRepresentable` / `NSEvent`) for low-latency keyboard interception and smooth pan/zoom, `ImageIO` (`CGImageSource`) for fast image decoding, and `Vision` framework (optional) for one-tap face-centered zoom.
- **Design Aesthetic:** Dark-mode-first, distraction-free macOS native look (translucent vibrancy sidebar/filmstrip, SF Symbols, full-screen support).
- **Deliverables:** Provide the complete Xcode project structure, core Swift files (`PhotoStore`, `ImageCacheManager`, `FinderTagService`, `CullingView`, `CompareView`), and build instructions.