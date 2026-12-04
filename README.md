<p align="center">
  <img src="Resources/AppIcon.png" width="128" height="128" alt="Leaf app icon">
</p>

<h1 align="center">Leaf</h1>

<p align="center">
  A quiet, native macOS editor for LaTeX that works fully offline and keeps your Overleaf projects in sync.<br>
  <em>Vibe coded with <a href="https://claude.ai">Claude</a> by Anthropic.</em>
</p>

<p align="center">
  <img src="docs/screenshots/seaside-light-opaque.png" width="32%" alt="Leaf with LaTeX source on the left and the typeset PDF on the right: Seaside colors, light theme, opaque background, IBM Plex Mono">
  <img src="docs/screenshots/coral-dark-opaque.png" width="32%" alt="Leaf with LaTeX source on the left and the typeset PDF on the right: Coral colors, dark theme, opaque background, JetBrains Mono">
  <img src="docs/screenshots/fern-light-frosted.png" width="32%" alt="Leaf with LaTeX source on the left and the typeset PDF on the right: Fern colors, light theme, frosted background, Fira Code">
</p>
<p align="center">
  <img src="docs/screenshots/blossom-dark-frosted.png" width="32%" alt="Leaf with LaTeX source on the left and the typeset PDF on the right: Blossom colors, dark theme, frosted background, Source Code Pro">
  <img src="docs/screenshots/picnic-light-clear.png" width="32%" alt="Leaf with LaTeX source on the left and the typeset PDF on the right: Picnic colors, light theme, clear see-through background, SF Mono">
  <img src="docs/screenshots/sage-dark-light.png" width="32%" alt="Leaf with LaTeX source on the left and the typeset PDF on the right: Sage colors, dark theme, light see-through background, Menlo">
</p>
<p align="center"><sub>Color schemes in light and dark, on opaque, frosted and see-through windows, with a choice of fonts.</sub></p>

> [!NOTE]
> Leaf is an independent hobby project. It is **not affiliated with, endorsed by, or supported by Overleaf**;
> "Overleaf" is a trademark of its owner and is used here only to say what Leaf works with. Overleaf sync relies
> on Overleaf's unofficial web interface, which may change or break at any time; using it is your choice and
> your responsibility, including following [Overleaf's Terms of Service](https://www.overleaf.com/legal).
> Provided as is, without warranty: keep your own backups.

## Why Leaf

- **Offline first, Overleaf when online.** Edit a local folder; Leaf syncs it with your Overleaf project
  (free plan included) on open, after you save, and when the network returns. Edits made offline simply wait.
- **Never loses an edit.** If a file changed both here and on Overleaf, Leaf shows the line diff and asks:
  keep yours, take Overleaf's, or merge both when the changes don't overlap (a real three‑way merge).
- **Sees live Overleaf edits.** Text is read the way Overleaf's own editor reads it, so changes still open in a
  collaborator's browser are pulled too, not just what Overleaf has saved.
- **Precise source ⇄ PDF jumps.** ⌘‑click a line to highlight it in the PDF, or ⌘‑click the PDF to land on
  the exact line, even inside `align` environments and beamer frames, where SyncTeX alone only knows the
  `\end` line. Leaf aligns the page's glyphs with the source to find the right line.
- **Typesets locally** with `latexmk` (pdfLaTeX, XeLaTeX or LuaLaTeX); errors are listed under the editor and
  jump to their line. Build files stay in a hidden `.leaf/` folder.
- **Native and minimal.** AppKit text editing with LaTeX highlighting and no "smart" substitutions, the
  standard find bar (⌘F), ⌘/ to comment lines, PDFKit preview that keeps your page and zoom across
  rebuilds, and a frosted, see‑through window in light or dark themes.
- **Themes and colors.** Light, dark or matching the system; four window backgrounds, from opaque through
  frosted and light to clear; and seven color schemes, each in a light and a dark version (Classic, Seaside,
  Coral, Picnic, Fern, Blossom, Sage), with vivid LaTeX highlighting: commands, environments and maths each in
  their own hue. Every scheme is checked for contrast (WCAG 2 and APCA) and for color blindness on every
  background, and on a see‑through window Leaf measures what is really behind it and offers only the
  schemes that stay readable there (see [Colors](#colors)). Editor font and size are yours to pick, and
  each project window can have its own look.
- **One window per project.** Each project opens in its own window, with its own editor, PDF, typesetting and
  sync, so several papers stay open side by side without touching each other. Leaf reopens them next time.
- **Private.** No account, no telemetry. For Overleaf, only the session cookie is kept, in your Keychain.

## Build and run

### For people

You need a Mac with **macOS 14 or later**, plus:

1. **Apple's developer tools:** install Xcode from the App Store, or just run `xcode-select --install` in
   Terminal.
2. **A TeX distribution** with `latexmk`, e.g. [MacTeX](https://tug.org/mactex/).

Then, in Terminal:

```sh
git clone https://github.com/subhophy/leaf.git
cd leaf
./scripts/make-app.sh
open build/Leaf.app
```

Drag `build/Leaf.app` to Applications if you like. Try it on the bundled example with *File ▸ Open Project…*
and the `Examples/sample-paper` folder, then press ⌘B to typeset.

<details>
<summary>If the build fails with errors about SwiftUI macros (Command Line Tools only, no Xcode)</summary>

Build against the older SDK that ships with the tools:

```sh
SDKROOT=/Library/Developer/CommandLineTools/SDKs/MacOSX26.5.sdk SWIFT_BUILD_FLAGS="--build-system native" ./scripts/make-app.sh
```

</details>

Optional: run `./scripts/make-signing-identity.sh` once. Builds are then signed with a stable local
certificate, so macOS remembers your Keychain "Always Allow" across rebuilds.

### For AI agents

```text
GOAL      Build Leaf.app from source and confirm it runs.
PLATFORM  macOS ≥ 14 on the machine that will run the app (it cannot be built on Linux).
REQUIRES  swift ≥ 5.9 (`swift --version`); latexmk and synctex on PATH or in /Library/TeX/texbin
          (only needed to typeset, not to build).

STEPS
  1  git clone https://github.com/subhophy/leaf.git && cd leaf
  2  ./scripts/make-app.sh
       on "external macro implementation type … could not be found" or similar SwiftUI macro errors,
       or when only the Command Line Tools are installed, run instead:
       SDKROOT="$(ls -d /Library/Developer/CommandLineTools/SDKs/MacOSX[0-9]*.sdk | grep -v MacOSX27 | tail -1)" \
         SWIFT_BUILD_FLAGS="--build-system native" ./scripts/make-app.sh
  3  test -x build/Leaf.app/Contents/MacOS/Leaf          # build succeeded
  4  open build/Leaf.app --args -LeafOpenProject "$PWD/Examples/sample-paper" -LeafTypesetOnOpen YES
  5  wait for Examples/sample-paper/.leaf/build/main.pdf  # typeset succeeded (needs latexmk)

SUCCESS   step 3 passes; after step 5 the window shows main.tex beside its PDF.
NOTES     - make-app.sh prints "Built build/Leaf.app"; warnings about Swift 6 concurrency are expected.
          - -LeafOpenProject opens a folder without changing the remembered windows.
          - -LeafBench out.json (with -LeafOpenProject on a throw-away copy; it types into the file)
            measures launch, idle CPU, memory, scroll frame pacing and typing, writes JSON and quits.
            Add -LeafExtraProjects <folder of throw-away copies> to measure with 1, 3 and 5 windows.
          - Do not use the user's own projects for tests or screenshots; use Examples/sample-paper.
          - The app keeps per-project state in <project>/.leaf/ (build output, sync state, logs).
```

## Three ways to work on a project

1. **A local project, no Overleaf.** Choose *File ▸ New Project…* (⌘N) and give it a name: Leaf makes a folder
   with a starter `main.tex` and opens it. Or open any folder you already have with ⌘O. Nothing leaves your Mac.
2. **An existing Overleaf project.** Choose *File ▸ Open from Overleaf…* (⇧⌘O), sign in, then pick the project
   and where to keep it. Leaf downloads it into a new folder and keeps the two in sync from then on.
3. **A local project, new on Overleaf.** With the folder open, choose *File ▸ Put on Overleaf…*. Leaf creates
   an Overleaf project with the same files and links the folder to it; it then syncs just like 2.

**What syncs.** All of the project's files, text and images alike, in both directions: after you save, when
the network returns, and on *Sync Now* (⇧⌘S). Leaf's own `.leaf/` folder (build output, sync state, logs),
hidden files and LaTeX build debris (`.aux`, `.log`, …) stay on your Mac. A folder can also be linked to an
existing Overleaf project in *Sync Settings…*; Leaf then asks about every file that differs between the two.

## Using Leaf

| | |
|---|---|
| ⌘N / ⌥⌘N | New project / new file in the open project |
| ⌘O / ⇧⌘O | Open a local folder / open a project from Overleaf |
| ⌘B · ⇧⌘L | Typeset · show the LaTeX log |
| ⌘‑click | Jump between source and PDF (either direction) |
| ⌘F · ⌘/ | Find & replace · comment or uncomment lines |
| ⇧⌘S | Sync now |
| ⌘+ ⌘− ⌘0 · ⌥⌘T | Text size · light/dark, for the front window |
| ⌥⌘1 – ⌥⌘4 | View: editor and PDF (default) · editor only · PDF only · editor and PDF in separate windows |
| ⌘, | Settings: the look every window starts with (theme, colors, background, font) |

Opening or creating a project gives it a new window (an empty window takes it instead); opening one that's
already open brings its window to the front. Right‑click (two‑finger tap) the file name in the title bar for
*Show in Finder*, *Copy Path* and *Open Project Folder*; ⌘‑click it for the folder path. The title bar sits over
the editor only, with the sync status, the window's settings (the sliders) and Typeset; the PDF runs to the
window's top edge. *PDF only* looks just like the PDF's own window in *separate windows*: the PDF under a plain
title bar, with the menus and shortcuts for everything else. A look chosen in a window's settings stays with that project; what it never changed
follows Settings (⌘,). *Open from Overleaf* on a project already on your Mac opens that folder rather than
downloading it again.

Right‑click a `.tex` file in the sidebar to make it the main file. Sync is set up in the title bar's sync menu
(*Sync Settings…*); without it Leaf is a purely local editor.

## How sync works

Let $B$ be the file hashes (path → SHA‑256) at the last sync, $L$ the local ones and $R$ Overleaf's. For each path $p$:

| Condition | Meaning | Action |
|---|---|---|
| $L(p)=R(p)$ | in sync | none |
| $L(p)=B(p)\neq R(p)$ | edited on Overleaf | write $R(p)$ locally |
| $R(p)=B(p)\neq L(p)$ | edited here | upload $L(p)$ |
| otherwise | edited on both sides | hold $p$ and ask (diff, keep / take / merge) |

The offline queue is implicit, $Q=\{p : L(p)\neq B(p)\}$, so it survives quitting or crashing with no journal.
$B$ belongs to the project the folder is linked to: linking another one starts afresh with $B=\varnothing$,
so that first sync can pull, upload or ask, but never delete. Merges use `diff3 -m` against the last synced
text, kept in `.leaf/base/`; undecided conflicts wait in `.leaf/conflicts.json`. Failures back off exponentially (30 s … 30 min); an expired session or HTTP 429 pauses
sync until you act. Every sync writes one line to `.leaf/sync.log`.

**About the Overleaf connection.** Overleaf's Git bridge needs a paid plan, so Leaf talks to Overleaf the way its
web editor does: you sign in on Overleaf's own page (Google sign‑in goes through a private browser window),
and Leaf keeps only the session cookie. This is unofficial: Overleaf may change it at any time and its terms may
not allow it. Leaf uploads only changed files, never polls in the background, and stops on rate limits.
Deleting files on Overleaf isn't supported yet.

## Colors

Classic sets the colors most code editors use by default on plain white or charcoal, with no tint. Six
more schemes, each light and dark, are built around a palette of four colors: Seaside (cream, sage
mint, dusty blue, orange), Coral (dark teal, coral, peach, sage teal), Picnic (tomato red, peach, cream,
lime), Fern (navy, slate, pale greens), Blossom (pinks, cream, apricot) and Sage (sage greens, mint white).
The palette gives the background, text and selection, and the hues of the three accents: commands,
environment names and maths, each kind its own hue, with braces and comments muted.

- **Vivid but legible.** Light themes set dark, saturated colors on a light page; dark themes light, pastel
  ones on a dark page. Body text needs at least 7:1 (WCAG 2) and APCA Lc 75; everything else, comments
  included, 4.5:1 and Lc 60. Within that, accents are near the most colorful sRGB allows at their lightness.
- **Apart, and off the page's hue.** Every pair of kinds stays at least ΔE_OK 0.08 apart (0.06 for
  comments and braces), and accents keep off the background's own hue where the palette allows. For color
  blindness the floor is lower, ΔE_OK 0.02 in Brettel–Viénot–Mollon simulations, so the palettes keep their harmony.
- **No glow.** In dark themes no color is lighter than about #E6E6E6 or very saturated, and light text is
  drawn without font smoothing, so letters don't seem to glow on a dark or see‑through pane.

On a see‑through background the colors are checked against what shows through: *Frosted* against any
desktop, *Light* and *Clear* against what is actually behind the window, measured with the Screen Recording
permission (macOS asks once; Leaf takes only a small blurred image of that area, reduces it at once to its
darkest and lightest colors, and keeps or sends nothing). Where a color falls short, the accents darken or
lighten together, keeping their hue. A scheme that would lose too much color or contrast isn't offered: the
Colors menu lists only the schemes that stay legible there, and the one you picked comes back when it fits
again. Without the permission, Light and Clear would have to hold over any desktop, which no colors can, so
they aren't offered.

## Code map

| Area | Files |
|---|---|
| App, windows, menus | `LeafApp.swift`, `Projects.swift`, `WindowHooks.swift`, `ContentView.swift`, `SplitPane.swift`, `Bench.swift` |
| Look and colors | `EditorAppearance.swift`, `ColorSchemes.swift`, `Contrast.swift`, `Backdrop.swift` |
| Editor | `EditorView.swift`, `LaTeXHighlighter.swift` |
| Typesetting, PDF | `Compiler.swift`, `PDFPreview.swift`, `Shell.swift` |
| Source ⇄ PDF | `SyncTeX.swift`, `LayoutAlign.swift`, `LayoutPage.swift`, `PDFStreamOrder.swift` (benchmark: `scripts/syncbench`) |
| Project state | `ProjectStore.swift`, `FileNode.swift` |
| Sync | `SyncEngine.swift`, `Conflicts.swift`, `SyncBackend.swift`, `OverleafWebBackend.swift`, `SyncViews.swift` |
| Overleaf sign‑in | `OverleafLogin.swift`, `BrowserLogin.swift`, `OverleafProjectsView.swift`, `Keychain.swift` |

## License

[MIT](LICENSE) for Leaf's code. The bundled fonts in `Resources/Fonts` (IBM Plex Mono, JetBrains Mono, Fira
Code, Source Code Pro) keep their own SIL Open Font License.
