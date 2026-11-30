<p align="center">
  <img src="docs/icon.png" width="160" alt="Selecta app icon">
</p>

<h1 align="center">Selecta for Mac</h1>

<p align="center">Fast, keyboard-first photo culling for macOS.</p>

Selecta is a culling app for the Mac in the spirit of Adobe Bridge and Photo Mechanic. A **project** gathers the shots for one job from your **Photos library** or from a **folder or SD card**, right where they are: nothing is copied and originals are never modified. Rate, flag and label at speed, put the keepers in posting order, then export, share or make a Photos album. For folder photos, ratings and labels are also written as **XMP sidecars** next to the originals, so Lightroom and Bridge see them too. Everything runs offline; the only network use is Apple's map tiles when you open a map.

> **Selecta never modifies, re-encodes or deletes your originals.** Removing a photo from a project only makes the project forget it. Exports are byte-for-byte copies.

## What it does

- 🗂️ **Projects.** One per trip, shoot or post. Rename, sort the sidebar (Recently Opened, Newest, Oldest, Name, Most Photos), names are unique, and deleting always asks first (Return means Cancel).
- 📥 **Two sources, read in place.** Browse any Photos album (Recently Added or Date Taken order, RAW / Normal and photo / video filters), or add a folder or SD card. RAW+JPEG pairs (`DSC01234.ARW` + `DSC01234.JPG`) show as one shot. 28 RAW formats from all major camera makers.
- 🖼️ **Grid or list.** A thumbnail grid with drag-to-select, or a Bridge-style list with a large preview beside it. List columns: Name, Date, Size, Type, Rating, Label, Flag, No., Camera, Resolution. Click a header to sort; columns drop out gracefully when the window gets narrow.
- 📁 **Tabs and filters.** All / Picks / Not Picks / Rejects tabs, plus filters for rating (★1+ to ★5+, Unrated), flag and file type, and sorting by capture time, filename, rating, type, camera or posting order.
- ⭐ **Cull at speed.** 0 to 5 stars, pick / reject flags, Lightroom color labels, with undo. All from the keyboard.
- 🔍 **Loupe.** Full-size view with zoom to 100%, filmstrip, RGB histogram, info overlay and a Details panel (camera, lens, exposure, dimensions, dates) with a location mini map. Videos play with sound.
- 🔢 **Posting order.** Turn on **Number** and click photos in the order you'll post them. Sorted by Number, drag photos in the grid to reorder. The **Arrange** sheet shows the order as a grid or list to drag around, **Preview** shows it as a Story, a carousel Post (4:5, 1:1 or original crop) or your Profile grid, and **Share Numbered in Order** sends them off in sequence. Taking a used number pushes the older photo, and the run right after it, one later.
- 🗺️ **Maps.** A map of the project's photos, and one map of all projects, color-coded by project with chips to show or hide each. Both have a filter row (All / Picks / Not Picks / Rejects / Numbered, minimum stars).
- 📤 **Out the door.** Export originals (RAW + JPEG, RAW only or JPEG only) with XMP sidecars to any folder, share via the system share menu, or create a new Photos album from a selection.
- ⚙️ **Settings.** Appearance, thumbnail cache, filenames on thumbnails, thumbnail size, black loupe background, histogram, export "keepers" rule (minimum rating, include picks), sidecar on/off and naming (`DSC01234.xmp` or `DSC01234.ARW.xmp`).

## ⌨️ Keyboard first

Every action has a key. **Hold ⌥ (Option) for a moment and every control shows its shortcut** right on screen; let go and the hints disappear. ⌥ combos and ⌥-drags never flash the hints.

The full list is always one key away under **Help ▸ Keyboard Shortcuts (⇧⌘K)**. Menu shortcuts use letters and digits only, so they work on US and German layouts alike.

<table>
<tr><td valign="top">

**Projects**

| Action | Keys |
|---|---|
| New Project | ⌘N |
| Keyboard Shortcuts | ⇧⌘K |

**Grid**

| Action | Keys |
|---|---|
| Move | ← ↑ → ↓ |
| Extend selection | ⇧ + arrows |
| Open photo | Return / Space |
| Select All | ⌘A |
| Deselect All | ⇧⌘A |
| Clear selection | Esc |
| Undo | ⌘Z |
| Remove from Project… | ⌘⌫ |
| Show All | ⌘1 |
| Show Picks | ⌘2 |
| Show Not Picks | ⌘3 |
| Show Rejects | ⌘4 |
| Larger Thumbnails | ⌘+ |
| Smaller Thumbnails | ⌘- |
| Thumbnail size | Pinch |

**List**

| Action | Keys |
|---|---|
| As Grid | ⌥⌘1 |
| As List | ⌥⌘2 |
| Grid / List | G / L |
| Move in list | ↑ / ↓ |
| Extend selection | ⇧ + ↑ / ↓ |
| Open photo | Return / Space |
| Sort by column | Click header |

</td><td valign="top">

**Photo** (selection in grid or list, or the loupe)

| Action | Keys |
|---|---|
| Rating | 0–5 |
| Pick | P |
| Reject | X |
| Unflag | U |
| Color label (red, yellow, green, blue) | 6–9 |
| Next Photo | → |
| Previous Photo | ← |
| Info Overlay | I |
| Details | ⌘I |
| Zoom Fit / 100% | Z |
| Filmstrip | F |
| Histogram | H |
| Remove from project (loupe) | ⌫ |
| Close photo / details | Esc |

**Numbering**

| Action | Keys |
|---|---|
| Numbering Mode | ⇧⌘N |
| Set Number… | ⌥⌘N |
| Posting Order | ⇧⌘O |
| Undo last number (while numbering) | ⌘Z |
| Stop numbering | Esc |

**Preview**

| Action | Keys |
|---|---|
| Preview | ⇧⌘P |
| Story | S |
| Post | P |
| Grid | G |
| Step story / page post | ← / → |
| Pause story | Space |
| Close | Esc |

**Maps**

| Action | Keys |
|---|---|
| Project Map | ⇧⌘M |
| All-Projects Map | ⌥⇧⌘M |
| Close | Esc |

</td></tr>
</table>

## The screens

**Project grid**

```
┌──────────────────┬─────────────────────────────────────────────────────┐
│ Selecta  (…) (+) │ Summer Trip            Undo  Add  Order  Share  (…) │
├──────────────────┼─────────────────────────────────────────────────────┤
│ PROJECTS         │ [All] Picks  Not Picks  Rejects   [Grid|List] Number│
│ Summer Trip      │ ★ Any rating   Any flag   All types   Sort   Clear  │
│   40 photos      ├─────────────────────────────────────────────────────┤
│ City Walk        │ ┌───────┐ ┌───────┐ ┌───────┐ ┌───────┐ ┌───────┐   │
│   12 photos      │ │ (1)   │ │       │ │ (2)   │ │       │ │       │   │
│                  │ │       │ │       │ │       │ │       │ │       │   │
│                  │ └───────┘ └───────┘ └───────┘ └───────┘ └───────┘   │
│                  │  ★★★ P     ★★        ★★★★ P    X         ★          │
│                  │ ┌───────┐ ┌───────┐ ┌───────┐ ┌───────┐ ┌───────┐   │
│                  │ │       │ │ (3)   │ │       │ │       │ │       │   │
│                  │ └───────┘ └───────┘ └───────┘ └───────┘ └───────┘   │
│ ⇧⌘K              │ 40 shots                     drag = select a run    │
└──────────────────┴─────────────────────────────────────────────────────┘
```

**List view with preview**

```
┌────────────────────────────────────────────────────┬───────────────────┐
│ Name ▲        Date        Size  Type  Rating  No.  │                   │
├────────────────────────────────────────────────────┤   ┌───────────┐   │
│ DSC01231      12.06 09:14 24 MB RAW+J ★★★      1   │   │           │   │
│ DSC01232      12.06 09:15 23 MB RAW+J ★★           │   │   photo   │   │
│▌DSC01233      12.06 09:15 25 MB RAW+J ★★★★     2  ▐│   │           │   │
│ DSC01234      12.06 09:17 22 MB RAW+J              │   └───────────┘   │
│ IMG_0412      12.06 10:02  3 MB HEIC  ★            │  DSC01233         │
│ IMG_0413      12.06 10:05 48 MB MOV                │  RAW+J  ★★★★  P   │
│                                                    │                   │
│ + Label, Flag, Camera, Resolution when wide enough │  ←→ drag to resize│
└────────────────────────────────────────────────────┴───────────────────┘
```

**Loupe**

```
┌────────────────────────────────────────────────────────┬───────────────┐
│ ‹ Back   DSC01233 · 3 of 40              Z  F  H  ⌘I   │ Details       │
├────────────────────────────────────────────────────────┤ Camera  ILCE-7│
│ f/2.8 · 1/500 s · ISO 100                ┌──────────┐  │ Lens    24-70 │
│ RAW+J · 6000 × 4000                      │ RGB hist │  │ Aperture f/2.8│
│                                          └──────────┘  │ Shutter 1/500 │
│              ┌──────────────────────────┐              │ ISO     100   │
│              │                          │              │ ┌───────────┐ │
│              │          photo           │              │ │  mini map │ │
│              │                          │              │ │     o     │ │
│              └──────────────────────────┘              │ └───────────┘ │
│  ☆☆☆☆☆   Pick  Reject   ● ● ● ● ●   No. 2              │               │
├────────────────────────────────────────────────────────┤               │
│ ▣ ▣ ▣ [▣] ▣ ▣ ▣ ▣ ▣                       filmstrip    │               │
└────────────────────────────────────────────────────────┴───────────────┘
```

**Preview sheet**

```
┌─────────────────────────────────────────────────────────────┐
│ Preview           [Story]  Post   Grid                 Done │
├─────────────────────────────────────────────────────────────┤
│   Story (9:16)       Post (4:5 / 1:1 / Original)   Profile  │
│  ┌────────────┐      ┌─────────────────┐          ┌──┬──┬──┐│
│  │━━━━ ──── ──│      │ summer_trip     │          │1 │2 │3 ││
│  │            │      │ ┌─────────────┐ │          ├──┼──┼──┤│
│  │   photo 1  │      │ │   photo 1   │ │          │4 │5 │6 ││
│  │            │      │ │       1/3   │ │          ├──┼──┼──┤│
│  │            │      │ └─────────────┘ │          │  │  │  ││
│  │            │      │      ● ○ ○      │          └──┴──┴──┘│
│  └────────────┘      └─────────────────┘                    │
│  ←/→ step · Space pause · S / P / G switch · Esc close      │
└─────────────────────────────────────────────────────────────┘
```

## Feature map

```mermaid
mindmap
  root((Selecta for Mac))
    Projects
      Rename, unique names
      Sort sidebar
      Delete with confirmation
    Sources
      Photos albums in place
      Folder or SD card
      RAW and Normal filters
      RAW+JPEG pairing
    Culling
      Stars, flags, color labels
      Undo
      Drag to select
      All, Picks, Not Picks, Rejects
      Rating, flag, type filters
    Views
      Thumbnail grid
      Bridge-style list with preview
      Sortable columns
    Loupe
      Zoom fit and 100 percent
      Filmstrip and histogram
      Info overlay
      Details with mini map
      Video with sound
    Posting order
      Click to number
      Drag to reorder
      Arrange sheet
      Story, Post, Profile preview
      Share in order
    Output
      Byte-for-byte export
      XMP sidecars
      Share menu
      New Photos album
    Maps
      Project map
      All projects, color-coded
    Keyboard
      Hold Option for hints
      Shortcut window
```

## How a project flows

```mermaid
flowchart LR
    A["New project ⌘N"] --> B{"Add photos"}
    B -->|"Photos library"| C["Browse an album<br/>RAW / Normal,<br/>photos / videos"]
    B -->|"Folder or SD card"| D["Scan in place<br/>RAW+JPEG paired,<br/>XMP sidecars read"]
    C --> E["Select and add"]
    D --> E
    E --> F["Grid or list"]
    F --> G["Cull<br/>0–5, P / X / U, 6–9"]
    G --> H["Picks / Not Picks /<br/>Rejects tabs"]
    H --> I["Number in<br/>posting order"]
    I --> P["Arrange and<br/>Preview"]
    P --> J{"Hand off"}
    J -->|"Export"| K["Originals + XMP<br/>to a folder"]
    J -->|"Share"| L["Share menu,<br/>in order"]
    J -->|"Album"| M["New Photos album"]
```

## How it's built

SwiftUI on macOS 14+, with SwiftData for state, PhotoKit for the library, ImageIO for previews and metadata, and MapKit for maps. No third-party dependencies.

```mermaid
flowchart TB
    subgraph Views["SwiftUI views"]
      R["MacRootView<br/>project sidebar"]
      P["MacProjectView<br/>grid, list, tabs, filters"]
      L["MacLoupeView<br/>loupe, filmstrip, details"]
      O["Posting order<br/>arrange, preview"]
      M["MacPhotoMapView<br/>maps"]
    end
    subgraph Model["Library (@Observable)"]
      LIB["items, filters, selection,<br/>ratings, undo, posting order"]
    end
    subgraph Storage["On this Mac"]
      SD[("SwiftData<br/>projects, ratings, sessions")]
      XMP[("XMP sidecars<br/>next to folder originals")]
    end
    subgraph Sources["Read in place"]
      PK["PhotoKit<br/>albums, RAW check, locations"]
      FS["Files and SD cards<br/>bookmarks"]
    end
    R --> LIB
    P --> LIB
    L --> LIB
    O --> LIB
    M --> LIB
    LIB <--> SD
    LIB <--> XMP
    LIB --> PK
    LIB --> FS
    MK["Apple MapKit tiles<br/>(only network use)"] -.-> M
```

```
Selecta/
  App/            entry point, menus (SelectaCommands), ShortcutCatalog,
                  hold-⌥ hints (ShortcutHints)
  Models/         CardItem, ProjectRecord, AssetRecord, sort and filter enums
  Services/       Library (state + logic), PhotoLibrarySource (PhotoKit),
                  ThumbnailStore, ExportManager, XMP, Histogram
  Views/          root, project, grid, list, loupe, filmstrip, info panel,
                  posting order, preview, maps, export, settings, shortcuts
SelectaMacTests/  unit tests
project.yml       XcodeGen manifest (the .xcodeproj is generated)
```

### Where your data lives

| What | Where |
|---|---|
| Originals | Untouched, in place: in your Photos library, a folder or on the card. Never copied, moved or rewritten. |
| Ratings, flags, labels | SwiftData in the app's container. For folder and card photos, stars and labels are also written as XMP sidecars next to the originals (switchable in Settings). Flags have no standard XMP field and stay in Selecta. |
| Posting order | SwiftData, per project. The same photo can have a different number in another project. |
| Photos-library items | Nothing is written into Photos. Selecta only reads, and adds to an album only when you ask it to create one. |

Ratings are keyed by card and base filename rather than full path, so they survive re-plugging a card. Sidecars found next to originals are read back on scan. If a card is locked or read-only, sidecar writes are skipped and happen at export instead.

## Build & install

You need **macOS 14+**, **Xcode 15 or newer** and [XcodeGen](https://github.com/yonaskolb/XcodeGen) (`brew install xcodegen`).

```bash
xcodegen generate          # makes SelectaMac.xcodeproj from project.yml
open SelectaMac.xcodeproj
```

Before building, set your own signing in `project.yml`: `DEVELOPMENT_TEAM` (your Apple Developer team) and `PRODUCT_BUNDLE_IDENTIFIER` / `bundleIdPrefix` (a reverse-DNS id you own). Run `xcodegen generate` again, then press **⌘R** in Xcode.

To install it like any other app, build a Release copy and move it to Applications:

```bash
xcodebuild -project SelectaMac.xcodeproj -scheme SelectaMac -configuration Release \
  -derivedDataPath build build
cp -R build/Build/Products/Release/SelectaMac.app /Applications/
```

```mermaid
flowchart LR
    A["project.yml"] -->|"xcodegen generate"| B["SelectaMac.xcodeproj"]
    B -->|"xcodebuild"| C["SelectaMac.app"]
    C -->|"copy"| D["/Applications"]
```

### Tests

178 unit tests cover RAW+JPEG pairing, XMP read and write, sidecar writes, filters and formatting, the list view, grid selection, posting order and reordering, projects, export, geotags, the shortcut catalog and the hold-⌥ hint logic.

```bash
xcodebuild test -project SelectaMac.xcodeproj -scheme SelectaMac -destination 'platform=macOS'
```

## Handing off to Lightroom or Bridge

- **Folder or card photos:** with sidecars on, stars and color labels are already next to the originals. Import the folder in Lightroom Classic or open it in Bridge.
- **Anything else:** export with XMP sidecars to a folder and import that.
- **Pick / reject flags** aren't part of standard XMP. Use them to choose what to export (the default "keepers" rule is ≥3★ or picked).

## Related

Selecta for Mac is a sibling of the iPhone app, [Selecta for iOS](https://github.com/JocularBiscuit/Selecta). They share the culling model and look, but this is a separate project with its own data. Projects and ratings do not sync between the two.
