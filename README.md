<p align="center">
  <img src="Resources/AppIcon.png" width="128" height="128" alt="Leaf app icon">
</p>

<h1 align="center">Leaf</h1>

<p align="center">
  A quiet, native macOS editor for LaTeX that works fully offline and keeps your Overleaf projects in sync.<br>
  <em>Vibe coded with <a href="https://claude.ai">Claude</a> by Anthropic.</em>
</p>

<p align="center">
  <img src="docs/screenshots/seaside-light.png" width="32%" alt="Leaf with the sidebar, LaTeX source and the typeset PDF side by side: Seaside colors, light theme, IBM Plex Mono">
  <img src="docs/screenshots/coral-dark.png" width="32%" alt="Leaf with the sidebar, LaTeX source and the typeset PDF side by side: Coral colors, dark theme, JetBrains Mono">
  <img src="docs/screenshots/fern-light.png" width="32%" alt="Leaf with the sidebar, LaTeX source and the typeset PDF side by side: Fern colors, light theme, Fira Code">
</p>
<p align="center">
  <img src="docs/screenshots/blossom-dark.png" width="32%" alt="Leaf with the sidebar, LaTeX source and the typeset PDF side by side: Blossom colors, dark theme, Source Code Pro">
  <img src="docs/screenshots/picnic-light.png" width="32%" alt="Leaf with the sidebar, LaTeX source and the typeset PDF side by side: Picnic colors, light theme, SF Mono">
  <img src="docs/screenshots/lavender-dark.png" width="32%" alt="Leaf with the sidebar, LaTeX source and the typeset PDF side by side: Lavender colors, dark theme, Menlo">
</p>
<p align="center"><sub>Color schemes in light and dark, with a choice of fonts.</sub></p>

> [!NOTE]
> Leaf is an independent hobby project, **not affiliated with, endorsed by, or supported by Overleaf**
> ("Overleaf" is its owner's trademark). Sync uses Overleaf's unofficial web interface, which may change or
> break at any time, unless you choose Overleaf's own Git integration (paid plans); using it is your choice, including following [Overleaf's Terms of Service](https://www.overleaf.com/legal).
> Provided as is, without warranty: keep your own backups.

## Why Leaf

- **Offline first.** Edit a local folder; Leaf syncs it with Overleaf (free plan included) on open, after you
  save, and when the network returns. Offline edits simply wait.
- **Never loses an edit.** If a file changed on both sides, Leaf shows the diff and lets you keep yours, take
  Overleaf's, or merge both when the changes don't overlap.
- **Sees live edits.** Changes still open in a collaborator's browser are pulled too, not just saved ones.
- **Precise source ⇄ PDF jumps.** ⌘‑click either side to land on the exact line, even inside `align`
  environments and beamer frames, where SyncTeX alone only knows the `\end` line.
- **Typesets locally** with `latexmk` (pdfLaTeX, XeLaTeX or LuaLaTeX), and fast: after an edit Leaf runs TeX
  just once when that is all it takes; with pdfLaTeX it keeps your preamble's packages loaded between typesets and
  reuses each TikZ picture until you change it (checking them all again, quietly, once you pause). Errors and warnings are marked at the
  exact characters TeX stopped at, even inside `\input` files; a count beside the Typeset button (▶) lists them all. Clicking
  one shows TeX's explanation and a fix where one is clear: for a misspelt command, environment, label,
  citation or file, the name your project actually has; for a missing or extra `$`, `{` or `}`, the edits
  that a quick TeX run on a copy of the project confirms. ⌘Z undoes a fix. Each error‑free typeset's
  PDF lands beside your main `.tex`, replacing the last, so the folder holds one: the latest, which sync also puts on Overleaf.
  TeX's other build files stay in `.leaf/build`; any that other tools leave beside your sources are hidden in Finder too. File ▸ Export
  PDF… saves it anywhere; File ▸ Export Project… saves the source files as a `.zip`, like Overleaf's Download Source.
- **Native and minimal.** AppKit editing with LaTeX and BibTeX highlighting, the standard find bar, and a PDF preview
  that keeps your page and zoom across rebuilds, all from one quiet title bar that floats over your text and pages, its controls on small glass pills. A slider
  switches between editor, PDF, both side by side, or separate windows. View ▸ Focus Mode (⇧⌘F) leaves just the sidebar button and ▶.
- **Your look.** Light or dark; opaque, frosted or see‑through windows; eight color schemes and a choice of
  fonts and margins. Optional reading aids: quiet line numbers, space between paragraphs, a line above each
  section, guides beside nested environments (click one to fold it) and a soft mark on the bracket
  that pairs with the one at the cursor. Settings, the View menu and the title bar's palette all
  change the same look, so every window always matches.
- **Completes as you write.** The commands, environments, labels, citations and files your project knows
  pop up as you type them. Leaf also learns your project's habits: when a line starts the way you often
  write it, the rest appears faintly after the cursor, and Tab takes it. It learns on your Mac, from your own files only.
- **To-dos that coauthors see too.** Notes from `todonotes`, `fixme`, `changes` and `easy-todo`, and
  `% TODO:` comments, show as marks beside the text, in a list in the title bar and in the sidebar. Showing or
  hiding them in the PDF only ever sets the packages' own options, so the file typesets the same on Overleaf.
  Edit ▸ Insert To-Do (⌃⌘T) adds one.
- **Promote to Macro.** Select some LaTeX and choose Edit ▸ Promote to Macro… (⌃⌘M): Leaf finds the places
  like it in your project, turns what differs among them into the macro's arguments, and replaces the ones
  you pick in one undoable step.
- **Outline beside the files.** The sidebar lists the project's files and, below them, the document's
  sections, theorems, labelled equations and figures, across `\input` files, kept current as you type.
  The part you are in stays highlighted; click any entry to go there.
- **One window per project**, each with its own editor, PDF and sync. Leaf reopens them next time.
- **Private.** No account, no telemetry. For Overleaf, only the session cookie, and your Git token if you use one, are kept, each in a file on your Mac that only your account can read.

## Build and run

You need **macOS 14 or later**, Apple's developer tools (Xcode, or `xcode-select --install`), and a TeX
distribution with `latexmk`, such as [MacTeX](https://tug.org/mactex/). Then:

```sh
git clone https://github.com/subhophy/leaf.git
cd leaf
./scripts/make-app.sh
open build/Leaf.app
```

Drag `build/Leaf.app` to Applications if you like. To try it, open `Examples/sample-paper` (⌘O) and press ⌘B.

The `experimental` branch has the newest work. Build it with `EXPERIMENTAL=1 ./scripts/make-app.sh` to get `build/Leaf Experimental.app`, a second app with its own icon, settings and Overleaf sign-in, which runs beside Leaf.

<details>
<summary>Build fails with SwiftUI macro errors (Command Line Tools only, no Xcode)?</summary>

Build against the older SDK that ships with the tools:

```sh
SDKROOT=/Library/Developer/CommandLineTools/SDKs/MacOSX26.5.sdk SWIFT_BUILD_FLAGS="--build-system native" ./scripts/make-app.sh
```

</details>

Optional: run `./scripts/make-signing-identity.sh` once, so macOS sees every rebuild as the same app and
remembers the folder permissions you gave it.

<details>
<summary>For AI agents</summary>

```text
GOAL      Build Leaf.app from source and confirm it runs.
PLATFORM  macOS ≥ 14 (cannot be built on Linux). REQUIRES swift ≥ 5.9; latexmk and synctex only to typeset.

STEPS
  1  git clone https://github.com/subhophy/leaf.git && cd leaf
  2  ./scripts/make-app.sh
       on SwiftUI macro errors ("external macro implementation type … could not be found"),
       or with only the Command Line Tools, run instead:
       SDKROOT="$(ls -d /Library/Developer/CommandLineTools/SDKs/MacOSX[0-9]*.sdk | grep -v MacOSX27 | tail -1)" \
         SWIFT_BUILD_FLAGS="--build-system native" ./scripts/make-app.sh
  3  test -x build/Leaf.app/Contents/MacOS/Leaf          # build succeeded
  4  open build/Leaf.app --args -LeafOpenProject "$PWD/Examples/sample-paper" -LeafTypesetOnOpen YES
  5  wait for Examples/sample-paper/.leaf/build/main.pdf  # typeset succeeded

NOTES     - Swift 6 concurrency warnings are expected.
          - -LeafOpenProject opens a folder without changing the remembered windows.
          - -LeafBench out.json (on a throw-away copy; it types into the file) measures launch, CPU,
            memory, scrolling and typing, then quits. -LeafExtraProjects <folder> adds 3 and 5 windows.
          - Test only on Examples/sample-paper. Per-project state lives in <project>/.leaf/.
```

</details>

## Working with Overleaf

- **Local only:** *File ▸ New Project…* (⌘N) or open any folder (⌘O). Nothing leaves your Mac.
- **From Overleaf:** *File ▸ Open from Overleaf…* (⇧⌘O), sign in, pick a project and a place to keep it.
- **To Overleaf:** with a folder open, *File ▸ Put on Overleaf…* creates a matching Overleaf project.

Linked projects sync all files, text and images, in both directions: a few seconds after you pause and
every ten or so while you type on, when you come back to Leaf from another app, when the network returns,
and on *Sync Now* (⇧⌘S). Leaf's `.leaf/` folder, hidden files and LaTeX build debris stay local.
An existing folder can also be linked in *Sync Settings…*; Leaf then asks about every file that differs.

**Sign‑in.** On every plan, Leaf talks to Overleaf the way its web editor does (for Git instead, see below).
You sign in in Leaf's own window, on Overleaf's page, with your email and password or with Google. Google
allows its sign‑in only in a real browser, so just Google's page opens in a small browser window of Leaf's
own, which closes by itself when you're done and remembers this Mac until you disconnect. Leaf keeps only the session cookie. It uploads only changed files, holds one connection for each open project, starts syncs at least 8 s apart, and waits longer when Overleaf asks it to.
Leaf deletes on Overleaf only what you delete in its sidebar and say yes to: right-click a file and choose *Delete…*.
Your copy goes to the Trash. A file that goes missing any other way comes back from Overleaf.
A file moved to another folder in the sidebar moves on Overleaf too.

### Editing live with others

The file open in the editor is edited live, as in Overleaf's own editor: what you type goes out at once, what
others type appears as they type it, and their carets show with their names. Two people can type in the same line.
Undo takes back only your own changes. When the connection drops you type on, and Leaf catches up when it is
back. The project's other files go by sync, which also starts when one of them changes on Overleaf.
Comments and tracked changes stay in the browser, and a file in Overleaf's newer document form goes by sync alone.
*Sync Settings… ▸ Edit live with others* turns live editing off.

Two changes $a$ and $b$ to the same text are fitted round each other by the server's own rule,
$T(a,b)=(a',b')$ with $b'\circ a = a'\circ b$. Leaf has one change on its way at a time and gathers the rest;
each change that arrives passes through both by $T$ before the editor shows it, and your Undo steps pass through
it too. When a connection returns, Leaf reads what was changed since the version it had, or, if Overleaf no
longer remembers, compares the texts. While a file is live no sync touches it, in any copy of Leaf, and $B$ below
follows what Overleaf has confirmed, so that after a quit or a crash a sync finds just the edits not sent yet.

### Syncing by Git

If a project's owner has a paid plan, everyone in the project may sync it by [Overleaf's own Git integration](https://docs.overleaf.com/integrations-and-add-ons/git-integration-and-github-synchronization/git-integration)
instead: *Sync Settings… ▸ Connect by ▸ Git*, with a token from Overleaf's account settings. Each project has its
own choice, and changing it keeps the project in step.

| | Sign‑in | Git |
|---|---|---|
| Plans | all | the project's owner needs a paid one |
| Supported by Overleaf | no | yes |
| The open file | live, about a second | a few seconds after you pause, at most every 30 s |
| Changes made on Overleaf | arrive by themselves | come with the next sync |
| Comments and tracked changes | stay in place | may move or get lost, says Overleaf |
| PDF put on Overleaf | at most every 2 minutes | at most every 30 minutes, as Git keeps each one |

By Git, a sync's files go up as one commit $c$ on the version $h$ it read. Overleaf takes $c$ only if $h$ is still
its latest; else Leaf reads the new version $h'$, merges files changed in both, and builds $c$ again on $h'$, up to
five times, then leaves it to the next sync. So while someone types without pause on Overleaf, your edits may wait
for them to stop, but nothing is written over. Git must be installed (`xcode-select --install`).

### How sync decides

Let $B$ be the file hashes at the last sync, $L$ the local ones and $R$ Overleaf's. For each path $p$:

| Condition | Meaning | Action |
|---|---|---|
| $L(p)=R(p)$ | in sync | none |
| $L(p)=B(p)\neq R(p)$, or $L(p)=\varnothing\neq R(p)$ | edited on Overleaf, or missing here | download |
| $L(p)=\varnothing$, $R(p)=B(p)$, and you deleted $p$ in Leaf | deleted here | delete on Overleaf |
| $L(p)=\varnothing$, $R(p)\neq B(p)$, and you deleted $p$ in Leaf | deleted here, edited there since | ask |
| $R(p)=B(p)\neq L(p)$ | edited here | upload |
| otherwise | edited on both sides | merge; ask if both changed the same lines |

So the offline queue is just $\{p : L(p)\neq B(p)\}$, which survives quitting or crashing. Linking a new
project starts from $B=\varnothing$, so the first sync never deletes. Merges are three‑way, by line, against
the last synced text. Each file is looked at again just before it goes up, and an edit made on Overleaf since
$R$ was read is merged in then. Text goes up as edits, the way Overleaf's own editor sends them, so what a
coauthor types in the meantime stays; failures back off from 30 s to 30 min; each sync logs one line to `.leaf/sync.log`.
The PDF Leaf writes beside the main `.tex` is build output and goes one way: a newly typeset one ($L(p)\neq B(p)$)
replaces whatever Overleaf has, at most once every two minutes. It is never downloaded, deleted or held as a conflict.
So with Leaf on two computers, Overleaf holds the PDF of whichever typeset last.

### Several copies at once

Two copies of Leaf (the stable and the experimental one, say) can have the same project open, and each can
sync it. What one saves appears in the other's editor, caret and Undo intact: with $S$ the text last read or
written, $E$ the editor's and $D$ the file's, a save writes $\mathrm{merge}(E, S, D)$, and Leaf asks only if
both changed the same lines. The same goes for any other program that edits the open file. Syncs take turns
through a lock that macOS releases when its holder quits or crashes, and each starts from $B$ on disk. An
upload $u$ is noted before it is sent; if a quit cut it off and later $R(p)=u$, it had arrived, and $B(p):=u$.
Each app has its own settings and its own Overleaf sign‑in.

## Shortcuts

| | |
|---|---|
| ⌘N / ⌥⌘N | New project / new file |
| ⌘O / ⇧⌘O | Open a folder / open from Overleaf |
| ⌘B · ⇧⌘L | Typeset · show the LaTeX log |
| ⌘' · ⇧⌘' | Next · previous error or warning |
| ⇧⌘E · ⌥⌘+ ⌥⌘− ⌥⌘0 | Export the PDF · zoom the PDF in, out, to fit |
| ⌥⌘G | Go to a page of the PDF |
| ⌃⌘S · ⇧⌘F | Show or hide the sidebar · Focus Mode |
| ⌥⌘P | Present the PDF full screen: ← → turn pages, Esc ends |
| ⌘‑click | Jump between source and PDF |
| ⌘F · ⌘/ | Find & replace · comment lines |
| ⌃⌘T · ⌃⌘M | Insert a to-do · promote the selection to a macro |
| ⌥⌘← ⌥⌘→ · ⇧⌥⌘→ | Fold · unfold the environment or section at the caret · unfold all |
| ⇧⌘S | Sync now |
| ⌘+ ⌘− ⌘0 · ⌥⌘T | Text size · light/dark |
| ⌥⌘1 – ⌥⌘4 | Editor and PDF · editor · PDF · separate windows |
| ⌘, | Settings: the look, and the view a project first opens in |

Drop files or folders on the sidebar to copy them into the project: onto a folder, or anything listed in it,
to put them there, and anywhere else for the project's main folder. Drag a file within the sidebar, or
right‑click it and choose *Move To*, to move it; Leaf offers to update the `\input`, `\includegraphics` and
`\bibliography` lines that name it.

A picture or a PDF in the sidebar (the built PDF too) opens in the editor's place, fitted to the room
it has. Right‑click a `.tex` file in the sidebar to make it the main file, or the title bar's file name
for *Show in Finder* and *Copy Path*. Each project keeps the view you last chose in its window; the engine is under
Typeset ▸ Engine.

## Colors

Each scheme is designed around its name, in a light and a dark version; the dark one is its light twin at night.
**Classic** is plain white or black paper with the colors most code editors start with, and PDF pages on grey.
**Paper** looks like a sheet of warm white or charcoal paper with a fine grain, written in blue, red and green ink.
The other six each have their own paper and code colors:

- **Seaside:** sky blue, sea blue, lagoon and driftwood
- **Coral:** shell pink, coral, lagoon, violet and rosewood
- **Picnic:** butter, leaf green, tomato, gingham blue and cocoa
- **Fern:** pale green, fern green, bark, stream blue and forest
- **Blossom:** blush, cherry pink, young leaf, spring sky and plum
- **Lavender:** lilac, violet, sage and dusty rose

Commands, environments and maths each get their own color; braces and comments stay quieter, so the LaTeX
reads at a glance without shouting. Text is easy to read on opaque and frosted windows, and dark themes avoid
neon so letters don't glow. Every scheme works with every background. *Light* and *Clear*
let more of the desktop through, so they look best over a calm wallpaper in the same tone as the theme.

## Code map

| Area | Files |
|---|---|
| App, windows, menus | `LeafApp.swift`, `Projects.swift`, `WindowHooks.swift`, `ContentView.swift`, `TitlebarHost.swift`, `WindowChrome.swift`, `SplitPane.swift`, `Observers.swift`, `Bench.swift` |
| Look and colors | `EditorAppearance.swift`, `SettingsView.swift`, `ColorSchemes.swift`, `Contrast.swift` |
| Editor | `EditorView.swift`, `Folds.swift`, `Delimiters.swift`, `TeXTextStorage.swift` (LaTeX-aware wrapping), `SyntaxHighlighter.swift`, `Completion.swift`, `CompletionPopup.swift`, `Predictor.swift` and `InlineSuggestion.swift` (ghost text that finishes the line) |
| Document structure | `TeXText.swift` (TeX characters, comments, lines), `TeXAtoms.swift` (LaTeX as TeX reads it), `TeXStructure.swift` (delimiters, environments, headings), `TeXOutline.swift` (outline and labels), `Sidebar.swift`, `ProjectNames.swift` (names for completion and fixes) |
| Typesetting, PDF | `Compiler.swift`, `TypesetCache.swift`, `TeXLog.swift`, `IssueMarks.swift`, `IssueViews.swift`, `IssueFix.swift`, `PDFPreview.swift`, `PDFWindow.swift`, `PDFPresentation.swift`, `Shell.swift` |
| Source ⇄ PDF | `SyncTeX.swift`, `LayoutAlign.swift`, `LayoutPage.swift`, `PDFStreamOrder.swift` (benchmark: `scripts/syncbench`) |
| To-dos, macros | `Todos.swift`, `TodoViews.swift`, `Promote.swift`, `PromoteCard.swift` |
| Project state | `ProjectStore.swift`, `FileNode.swift` (file tree, folder watching, `.leaf/` files), `Arrival.swift` (files dropped in), `FileMoves.swift` (moved files and the names that follow), `FileLock.swift` (turns between copies of Leaf; test: `scripts/share-test.sh`; deleting: `scripts/delete-test.sh`) |
| Sync | `SyncEngine.swift`, `SyncState.swift`, `Snapshot.swift`, `Conflicts.swift`, `TextMerge.swift`, `SyncBackend.swift`, `OverleafWebBackend.swift`, `OverleafDoc.swift`, `OverleafGitBackend.swift` (paid plans; test: `scripts/gitcheck`), `SyncViews.swift` |
| Live editing | `LiveSession.swift`, `OverleafChannel.swift` (the connection), `TextOp.swift` and `LiveText.swift` (fitting changes together), `EditHistory.swift` (Undo), `CoauthorCaret.swift` |
| Overleaf sign‑in | `OverleafLogin.swift`, `BrowserLogin.swift`, `OverleafProjectsView.swift`, `OverleafSession.swift` |

## License

[MIT](LICENSE) for Leaf's code. The bundled fonts in `Resources/Fonts` keep their own SIL Open Font License.
