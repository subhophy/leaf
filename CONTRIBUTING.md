# Working on Leaf

Leaf is a Swift package without outside dependencies: SwiftUI for the windows and controls, AppKit for the
editor and the title bar, PDFKit for the PDF. Fork it and change what you like; the license is MIT.

## Branches

- `main` is the stable version. The download on the website and on the releases page is built from it.
- `experimental` has the newest work. Start your branch there and open pull requests against it.

When a batch of changes on `experimental` has been tested, `main` moves up to it and a release is made.

## Build

You need macOS 14 or later and Swift 5.9 or later (Xcode, or `xcode-select --install`).

| Command | Makes |
|---|---|
| `./scripts/make-app.sh` | `build/Leaf.app`, for your own Mac |
| `EXPERIMENTAL=1 ./scripts/make-app.sh` | `build/Leaf Experimental.app`, with its own icon, settings and sign-in, to use beside Leaf |
| `DIST=1 ./scripts/make-app.sh` | `build/Leaf.zip`, the download, for Apple silicon and Intel |

If the build stops with "external macro implementation type … could not be found", you have only the Command
Line Tools. Build against the newest SDK in `/Library/Developer/CommandLineTools/SDKs` that works, for example:

```sh
SDKROOT=/Library/Developer/CommandLineTools/SDKs/MacOSX26.5.sdk SWIFT_BUILD_FLAGS="--build-system native" ./scripts/make-app.sh
```

Swift 6 concurrency warnings are expected. macOS treats each build as a new app and asks again for access to
your folders; run `./scripts/make-signing-identity.sh` once to avoid that.

## Where to change things

All paths are inside `Sources/Leaf` unless they start with `scripts` or `Resources`.

| To change | Edit |
|---|---|
| A color theme, or add one | `Look/ColorSchemes.swift`: a case, its line in `palettes`, and a light and a dark palette. Leaf adjusts colors that would be hard to read on the chosen background (`Look/Contrast.swift`). |
| The fonts on offer | `EditorFontChoice` in `Look/EditorAppearance.swift`; put the font file in `Resources/Fonts`. |
| The app's name, id, icon and version | The top of `scripts/make-app.sh`. For the icon, replace `Resources/AppIcon.icns` or edit `scripts/draw_icon.py`. |
| Menus and keyboard shortcuts | `App/LeafApp.swift` |
| The buttons in the title bar | `Window/TitlebarControls.swift` |
| Settings | `App/SettingsView.swift` |
| What is highlighted in the source | `Editor/SyntaxHighlighter.swift` |
| How LaTeX is run | `Typeset/Compiler.swift` |
| What Leaf says about a warning, and its fixes | `Typeset/Warnings.swift`: one entry of `rules` for each kind. For lines, equations, pictures and tables that don't fit, `Typeset/BoxFixes.swift`. `Typeset/Trial.swift` tries each fix on a copy and keeps those that work. |
| What Leaf finds in a bibliography | `Bibliography/BibChecks.swift` compares an entry with what it prints; `Bibliography/Bibliography.swift` reads what BibTeX and Biber say and finds duplicates; `Bibliography/BibDetails.swift` has the smaller checks (dates, numbers, journals). `Bibliography/BibNames.swift` reads people's names as BibTeX does and lists names that need capitals, `Bibliography/BibLetters.swift` writes accented letters, and `Bibliography/BibHabits.swift` finds what the entries do in two ways: people, journals, volumes, hyphens. `Bibliography/BibRepairs.swift` makes many fixes at once. `Bibliography/WrittenBibliography.swift` turns the bibliography into `\bibitem`s, and `Bibliography/BibLookup.swift` compares an entry with Crossref (by DOI, or title and authors) or arXiv, whose titles `Bibliography/BibProof.swift` tries in the document. |
| How formulas in titles are read and written | `Bibliography/Formulas.swift`: MathML, HTML, Unicode and badly coded TeX in, TeX out, and whether two titles print the same. `Bibliography/BibSymbols.swift` finds formulas typed in plain letters. |
| What Code Cleanup finds | `Typeset/Cleanup.swift` (what counts as unused, the proof, and which clashes are shown). `Typeset/CleanupItems.swift` reads the definitions, packages, labels and entries; to add a command that defines something, add a line to `definers`. `Typeset/CleanupTrace.swift` reads TeX's trace. |
| Comments and tracked changes | `Live/Reviewing.swift`: what there is and what you can do with it. `Live/TrackedRanges.swift` follows them through edits, step for step as Overleaf does (in Overleaf's newer documents, `Live/HistoryText.swift`). `Editor/ReviewMarks.swift` draws them in the text, `Editor/ReviewViews.swift` has the cards and the list, and `Editor/ReviewColumn.swift` places the cards beside the text. |
| Which server Leaf syncs with | `server` and `domain` in `Sync/OverleafSession.swift`. Only overleaf.com has been tried. |
| Sync with something else | Write a type that follows `SyncBackend` (`Sync/SyncBackend.swift`): four functions, which download the project, upload files, move a file and delete files. `Sync/OverleafGitBackend.swift` is an example. Return it from `makeBackend` in `Sync/SyncEngine.swift`. |

## The folders

| Folder | What is in it |
|---|---|
| `App` | The app, its menus and settings, the project window, the sidebar and the welcome window. `ProjectStore.swift` holds the state of one open project; start reading there. |
| `Window` | The title bar, the divider between the source and the PDF, and the window's background. |
| `Look` | Themes, fonts and the check that text is readable. |
| `Editor` | The text view, highlighting, folding, completion, to-dos, comments and Promote to Macro. |
| `TeX` | Reads LaTeX source: comments, environments, headings and labels. |
| `Typeset` | Runs `latexmk`, reads the log, and shows errors and their fixes. |
| `Bibliography` | Reads `.bib` files and what BibTeX or Biber made of them, finds what prints wrongly, and writes a bibliography out. |
| `PDF` | The PDF view, and the jumps between source and PDF. |
| `Sync` | Sync, conflicts, and the Overleaf requests and sign-in. |
| `Live` | Live editing with others: the connection, fitting changes together, comments and tracked changes, Undo and the others' carets. Sync uses the same connection. |

`Sources/LeafTextKit` is a small text storage in Objective-C, because one written in Swift is much slower in
long files.

## How sync decides

Leaf remembers the hash of every file at the last sync. Let $B$ be those hashes, $L$ the ones on your Mac now
and $R$ the ones on Overleaf. For each path $p$:

| Condition | Meaning | Action |
|---|---|---|
| $L(p)=R(p)$ | in sync | none |
| $L(p)=B(p)\neq R(p)$, or $L(p)=\varnothing\neq R(p)$ | changed on Overleaf, or missing here | download |
| $L(p)=\varnothing$, $R(p)=B(p)$, and you deleted $p$ in Leaf | deleted here | delete on Overleaf |
| $L(p)=\varnothing$, $R(p)\neq B(p)$, and you deleted $p$ in Leaf | deleted here, changed there since | ask |
| $R(p)=B(p)\neq L(p)$ | changed here | upload |
| otherwise | changed on both sides | merge if the changes are on different lines, else ask |

Files waiting to be uploaded are therefore $\{p : L(p)\neq B(p)\}$, and no separate queue has to survive a
crash. A newly linked project starts with $B=\varnothing$. Merges compare both versions, line by
line, with the text of the last sync. Text goes to Overleaf as small edits rather than whole files, so what
someone else types at that moment is kept.

The PDF that Leaf writes beside the main `.tex` file goes one way: a newly typeset one, $L(p)\neq B(p)$, replaces
whatever Overleaf has, at most once every two minutes (every 30 by Git, which keeps each one). It is never downloaded.

While a file is edited live, no sync touches it, and $B$ follows what Overleaf has confirmed. After a crash, a sync
therefore finds only the edits that were not sent yet.

## How sync by Git works

The files of a sync go up as one commit $c$ on the version $h$ that Leaf read. Overleaf takes $c$ only if $h$ is still
its latest version. If not, Leaf reads the new version $h'$, merges the files changed in both, and builds $c$ again on $h'$.
After five tries it leaves the rest to the next sync. While someone types on Overleaf without a pause, your edits may
therefore wait, but nothing is written over. Leaf's copy of the repository is kept outside the project folder.

## How live editing works

Leaf speaks the protocol of Overleaf's own editor. Two changes $a$ and $b$ to the same text are fitted together by
the server's rule, $T(a,b)=(a',b')$ with $b'\circ a = a'\circ b$, so both sides end with the same text. Leaf has one
change on its way at a time and gathers the rest. A change that arrives passes through both, and through your Undo
steps, before the editor shows it.

Overleaf has two formats for a text file: plain text (`Live/TextOp.swift`), and a newer one that also carries tracked
changes and comments (`Live/HistoryText.swift`). Both are edited live. While Track Changes is on for you on Overleaf,
your changes in Leaf are marked as tracked there.

## The connection to Overleaf

An open project has one connection (`Live/OverleafChannel.swift`), which sync and live editing share. It is a
WebSocket, or repeated web requests where a network lets no WebSocket through. Over it Overleaf says what changes in
the project, so Leaf keeps the list of files (`Live/RemoteFiles.swift`) and their texts at hand, and a sync asks only
for what is new. After ten minutes that is no longer relied on: the next sync reads
them again.

## Leaf's own files

Leaf keeps its own files for a project in a hidden `.leaf` folder inside it. `.leaf/sync.log` has a line for each
sync, and `.leaf/places.json` what you had open and where you were in it. None of them go to Overleaf.

## Try a change

Test on a copy of `Examples/sample-paper`, not on your own papers.

```sh
cp -R Examples/sample-paper /tmp/leaf-test
open -n build/Leaf.app --args -LeafOpenProject /tmp/leaf-test -LeafTypesetOnOpen YES
```

- `-LeafBench out.json` measures launch, scrolling, typing and memory, then quits. It types into the file.
- `scripts/gitcheck` checks sync by Git against a repository in a scratch folder.
- `scripts/filecheck` checks how files are read, written and merged. It runs without the app.
- `scripts/share-test.sh`, `scripts/delete-test.sh` and `scripts/livetest` run built copies of Leaf against each other or a
  stand-in server, and check that no text is lost. Each says at the top how to run it.
- `scripts/cleanup-test.sh` checks what Code Cleanup deletes in a built copy, and that ⌘Z brings it back.
- `scripts/places-test.sh` checks that a project reopens where it was left, in every view.
- `scripts/references-test.sh` checks the fixes of Check Bibliography and Write Out Bibliography in the same way.
- `scripts/make-stress-projects.py` makes projects of up to 50,000 lines.
