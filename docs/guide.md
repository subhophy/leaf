# Using Leaf

Leaf edits a LaTeX project that lives in an ordinary folder on your Mac. You write on the left, press ⌘B, and
read the PDF on the right. If you like, Leaf also keeps the folder in sync with a project on Overleaf.

This guide is for version 0.6. To install Leaf, see the [front page](../README.md#install).

**Contents:** [Start in five minutes](#start-in-five-minutes) · [The window](#the-window) · [Write](#write) ·
[Typeset and fix errors](#typeset-and-fix-errors) · [Move between source and PDF](#move-between-source-and-pdf) ·
[Work with Overleaf](#work-with-overleaf) · [To-dos](#to-dos) · [Macros](#turn-repeated-latex-into-a-macro) ·
[Change how it looks](#change-how-it-looks) · [Shortcuts](#shortcuts) · [When something goes wrong](#when-something-goes-wrong)

## Start in five minutes

1. **Open something.** On the first screen, choose one:
   - *New Project…* (⌘N) makes a folder with a small `main.tex` in it.
   - *Open Project…* (⌘O) opens a folder you already have.
   - *Connect to Overleaf…* signs you in. Then *Open from Overleaf…* (⇧⌘O) downloads one of your projects.
2. **Type.** Leaf saves by itself about a second after you stop.
3. **Press ⌘B** to typeset. The PDF appears beside the text.
4. **⌘-click** a line to find it in the PDF, or ⌘-click the PDF to find the line.

You can also open a `.tex` file from Finder: right-click it and choose *Open With ▸ Leaf*. Leaf opens the project the file
belongs to, with that file showing. A project is a whole folder, so keep each paper in a folder of its own. To open
them in Leaf with a double-click, choose *Use Leaf* when Leaf suggests it, or later in *Settings* (⌘,) under *General*. macOS then asks you to
confirm.

Typesetting needs TeX on your Mac. If it is missing, Leaf tells you and links to [MacTeX](https://tug.org/mactex/),
which is free. Writing and syncing work without it.

## The window

<img src="guide/window.png" width="100%" alt="A Leaf window with the numbers 1 to 7 on the parts described below">

1. **Sidebar.** The project's files, then the document's outline: sections, theorems, labelled equations, figures
   and tables. Click an entry to go there. ⌃⌘S hides the sidebar.
2. **File name and sync status.** Click the status for sync commands. Right-click the name for *Show in Finder* and
   *Copy Path*.
3. **Appearance.** Theme, colors, background and font.
4. **View.** Editor, editor and PDF, PDF, or two separate windows (⌥⌘1 to ⌥⌘4).
5. **Zoom and page.** Click the page number and type another to go to it.
6. **Export and Present.** Export saves the PDF, or the whole project as a `.zip`.
7. **Typeset.** The number of errors, warnings and to-dos appears beside it.

In a narrow window, some of these move into a » menu. Everything is also in the menu bar.

*View ▸ Focus Mode* (⇧⌘F) hides all of them, in every view. Move the pointer to the title bar to see them for a moment.
Press ⇧⌘F again to get them back.

## Write

**Complete names.** Type `\`, or open a `\ref{`, `\cite{`, `\begin{` or `\includegraphics{`, and a list shows the names
your project has. ↑ and ↓ choose, Tab or Return takes one, Esc closes the list. You don't need the start of a name:
`ener` finds `eq:energy`. Taking an environment also writes its `\end`.

<img src="guide/complete.png" width="75%" alt="After \ref{e, a list offers two equations, each with its formula">

**Finish a line.** When a line starts the way you have often written it, the rest appears in grey. Tab takes it, Esc
dismisses it, and typing on ignores it. Leaf learns this from the project's own files, on your Mac.

**Fold.** Click the thin bar beside an environment to fold it. For a section, move the pointer into the margin and click
the arrow beside its heading. ⌥⌘← folds what the cursor is in, and ⌥⌘→ unfolds it.

**Find and comment.** ⌘F finds, ⌥⌘F replaces, and ⌘/ comments or uncomments the selected lines.

**Pick up where you left off.** Leaf reopens the projects you had open when you quit, each with the same file at the
same place in the text and in the PDF. If someone changed a file meanwhile, Leaf finds your place by the text around it.

**Several files.** Leaf typesets the main file, marked with a star in the sidebar. To pick another, right-click it and
choose *Set as Main File*. ⌥⌘N makes a new file. Pictures and PDFs in the sidebar open in the editor's place.

**Add and move files.** Drag pictures, other files or folders from Finder onto the sidebar, or choose *File ▸ Add Files…*.
Leaf copies them and leaves the originals where they are. To move a file to another folder, drag it within the sidebar.
If your LaTeX uses the file, *Move and Update* corrects the path too. ⌘Z undoes a move, and undoes adding
files until they have synced.

**Delete files.** Right-click a file or folder in the sidebar and choose *Delete…*. If the project is on Overleaf, this
deletes it there too, for everyone, and Leaf asks you first. Your copy goes to the Trash, and ⌘Z brings the file back in
both places. Use this rather than Finder: a file removed in Finder comes back from Overleaf.

**Rename files.** Right-click a file or folder in the sidebar and choose *Rename…*. It is renamed on Overleaf too. If your
LaTeX uses it, *Rename and Update* corrects the name there. ⌘Z undoes it. A file renamed in Finder comes back under its
old name as well.

## Typeset and fix errors

⌘B typesets with pdfLaTeX. For XeLaTeX or LuaLaTeX, choose it once in *Typeset ▸ Engine*; the project remembers it.

Errors and warnings are underlined in the text. Click one to read what TeX said. If Leaf can work out a fix, such as
the right spelling of a command or a missing `$`, the card has a button for it. ⌘Z undoes a fix.

<img src="guide/error.png" width="100%" alt="The misspelt \farc is underlined, and its card offers \frac">

**Overfull and underfull boxes.** Leaf says what sticks out and by how much, such as “Equation too wide by 36.5 pt”, and
puts dots under its line's number; click the number for the card. The card offers edits for that spot: a break in the
equation before a particular `+` or `=`, a picture as wide as its column, less space between a table's columns, or a
place where a long formula or word may break.

**Other warnings.** Leaf also has fixes for common warnings about floats, page headers, bookmarks, fonts, link names, class
options and pictures, and for packages that clash or load in the wrong order.

**Bibliography.** Leaf compares each entry with what it prints, so it also finds mistakes that BibTeX and Biber don't mention:
“Γ” printed as “γ”, “Bose” as “bose”, a name split in the wrong place, a DOI that belongs to another volume, the same paper
listed twice. For what they do report, such as a missing comma or field, it opens the entry at the right place, and says so when
one entry keeps the whole list from being printed. It also finds a `%` inside an entry, where BibTeX skips the rest.
Formulas in titles are checked the same way: a missing `$`, `$$`, symbols your font lacks, formatting copied from a web page, capitals
that would turn small, and commands whose package isn't loaded.

Names are checked for what BibTeX does to them: accented letters it cuts in two or sorts after Z, initials it loses (`Smith, JB`),
“van der”, “Jr” and double surnames read in the wrong place, and one person or journal written in two ways.

Leaf also points out where one entry differs from the rest: a first page alone among page ranges, a word with a hyphen here and
a dash there, or a volume that is the year in one entry and the month in another.

*Maintenance ▸ Check Bibliography…* typesets and lists only these: what prints wrongly first, then what could be tidier. Tick what you
want and choose *Fix*. Leaf tries the fixes together on a hidden copy, makes those that work, and one ⌘Z undoes them all. What is a guess
or a matter of taste starts unticked.

Before it shows a fix, Leaf tries it on a hidden copy of your project. You see only fixes that remove the problem without
adding an error or making another line worse. If nothing works for a line of text, rewording it usually does.

⌘' goes to the next problem and ⇧⌘' to the previous one. Click the numbers beside Typeset to see the whole list.

After each typeset without errors, Leaf puts the PDF beside your main file, replacing the last one. TeX's other output
stays in a hidden folder.

If a project has its own `latexmkrc`, Leaf asks before using it, because that file can run any program on your Mac.
Say yes only if you trust everyone who can edit the project.

## Move between source and PDF

⌘-click works in both directions, and finds single lines inside an `align` or a beamer frame. If you have edited
a lot since the last typeset, press ⌘B first.

To give a talk, *View ▸ Present PDF* (⌥⌘P) shows the PDF full screen. The arrow keys turn pages and Esc ends it.

## Work with Overleaf

A free Overleaf account is enough. Leaf is not made by Overleaf. It talks to Overleaf the way the web editor does, which
Overleaf doesn't support and may change, so sync can stop working. Keep backups.

**Get a project from Overleaf.** Choose *File ▸ Open from Overleaf…* (⇧⌘O), sign in, and pick a project. It is saved in
an `Overleaf` folder in your home folder, unless you choose another.

**Put a folder on Overleaf.** Open the folder and choose *File ▸ Put on Overleaf…*. This makes a new Overleaf project
linked to it. Sign in first, if you haven't: click the status beside the file name and choose *Sync Settings…*, then
*Overleaf*.

**Signing in.** You sign in with Google or with your Overleaf email and password. Google allows this only in a real
browser, so that step needs Chrome, Edge, Brave or Chromium on your Mac.

**Write together.** The file you have open is shared live. What you type goes to Overleaf at once, and what your coauthors
type there appears as they type it, with their cursors and names. ⌘Z takes back only your own changes. Your
other files sync a few seconds after a save, and when something changes on Overleaf. ⇧⌘S syncs now. To work without
live editing, turn off *Edit live with others* in *Sync Settings…*.

**Work offline.** Go on writing. Your edits stay on your Mac, and Leaf sends them when you are back online.

The status beside the file name says where your edits are. Click it for the sync commands and to see who else is there.

| Status | Meaning |
|---|---|
| Local | This project is not linked to Overleaf. |
| Live | The open file is shared with Overleaf as you type. |
| Synced | Both sides are the same as of the last sync. |
| Edited | Your last edits are not on Overleaf yet. |
| Syncing | Leaf is comparing and copying files. |
| Offline | No connection. Your edits go up later. |
| Conflict | Both sides changed the same thing. Leaf needs you to choose. |
| Waiting | A file has characters Overleaf's editor can't hold. Click to choose how to send it. |
| Signed out | Sign in again to go on syncing. |
| Sync error | Something failed. Click to read why. |

**When you and a coauthor both changed a file while you were apart,** Leaf merges edits to different lines by itself. If
both changed the same lines, or the file isn't text, Leaf asks you to choose *Keep Mine* or *Use Overleaf's*.
It also asks if one of you deleted a file that the other changed. *Decide Later* leaves the file alone until you
choose.

<img src="guide/conflict.png" width="100%" alt="Your line and Overleaf's line one above the other, with the buttons Decide Later, Keep Mine and Use Overleaf's">

<a name="sync-by-git"></a>**Sync by Git.** Overleaf has its own Git integration, which it supports officially. Anyone in a project can use it if
the project's owner has a paid plan. In *Sync Settings…*, set *Connect by* to *Git* and paste a Git token, which you
make in your Overleaf account settings. To download a project this way, choose *Use Git…* in *Open from Overleaf…*.
Signing in is still the better choice on every plan, because Git is slower and not live: your edits go up a few seconds
after you pause, at most every half minute, and your coauthors' edits arrive when you save, open the project, come back
to Leaf or choose *Sync Now*. Overleaf also warns that Git can move or lose comments and tracked changes. You can change
between the two at any time. Git needs Apple's developer tools (`xcode-select --install`).

**Emoji and letters such as 𝔸.** Overleaf's editor can't hold them, so Leaf asks before such a file goes up. *Write as
Commands* changes them in the file to what TeX reads as the same: `𝔸` to `\mathbb{A}`, others to their number. ⌘Z takes it
back. *Send as It Is* keeps them, and Overleaf still typesets the file, but it can't be edited there or live until they
are gone, and its comments and tracked changes on Overleaf are lost. The file with `\documentclass` can't go that way.

**Comment.** Select some text and choose *Edit ▸ Add Comment…* (⇧⌘C). Everyone in the project sees the comment, in
Leaf and in the browser. Commented text is highlighted. Click it to read the comment, reply, or resolve it. This works on
a free plan too.

**Track Changes.** If the project's owner has a paid plan, choose *Edit ▸ Track Changes* (⇧⌘A), or *Reviewing* in the
title bar. What you type is then marked in green, a small red flag shows where you deleted something, and the others can
accept or reject each change. Click a change to see who made it and to accept or reject it. On a free plan you still see
the changes that are in a project.

The list beside the Typeset button has all comments and changes of the project, and lets you accept or reject all of
those in the open file, or reopen a comment. To keep the cards in view beside the text, choose *View ▸ Comments Beside
Text*; this needs a wide enough editor.

Comments and tracked changes need the live connection, so you can't add or answer them offline or with *Edit live with
others* turned off, nor in a file with characters Leaf can't edit live, such as an emoji or 𝔸. With Sync by Git they
aren't shown. If Overleaf lets you only view or comment in a project, comment in
the browser.

Track Changes is new and has so far only been tried on a test server that runs Overleaf's own code for it, not in a
project of a paid plan. If something looks wrong there, please
[report it](https://github.com/subhophy/leaf/issues), and use the browser for that project meanwhile.

## To-dos

Write `% TODO: check the sign` anywhere, or press ⌃⌘T. Leaf also knows the notes of the `todonotes`, `fixme`, `changes`
and `easy-todo` packages, so it shows your coauthors' notes too.

To-dos are listed in the sidebar and beside Typeset. Click one to go to it, and *Resolve* to remove it from the source.

<img src="guide/todos.png" width="60%" alt="The list beside Typeset with two to-dos and their sections">

*Typeset ▸ Show To-Dos in PDF* shows or hides the packages' notes in the PDF. It changes only the packages' own options,
so the file gives the same result on Overleaf. Comments never appear in the PDF.

If `todonotes` notes run off the page or come out too narrow, typeset, then open the warning on the `todonotes` line and
press its fix. It sets the width of the notes and leaves the text where it is.

## Turn repeated LaTeX into a macro

1. Select a piece you write often, such as `\langle \psi | \phi \rangle`.
2. Choose *Edit ▸ Promote to Macro…* (⌃⌘M).
3. Type a name. Leaf finds similar places in the project, and the parts that differ become arguments. Open the list of
   places to tick the ones to replace.
4. Press *Promote*. Leaf writes the `\newcommand` and replaces every ticked place. One ⌘Z undoes all of it.

<img src="guide/macro.png" width="85%" alt="Promote to Macro with the name \ket, its definition and one more place to replace">

## Clean up unused code

*Maintenance ▸ Code Cleanup…* lists the code that never reaches your PDF: commands and environments you defined and don't
use, packages nothing needs, bibliography entries nobody cites, labels nobody refers to, and files no document reads.
Tick what you want to delete. ⌘Z brings the code back, and files go to the Trash.

Before it deletes anything, Leaf typesets a hidden copy of your project without the ticked pieces and compares the PDFs.
Looking through a project takes from a few seconds to a minute or more, and your own typesetting goes on as usual. Your
documents have to typeset without errors first.

Some pieces start unticked because you may still want them: labels, files, code that is written in text the PDF doesn't
show, and packages without which the pages look the same but the PDF file differs. If the project is on Overleaf, deletions
go there too.

*Clashes* lists commands that are defined twice without a warning from LaTeX, by two packages or by a package and you, and
says which definition you get.

## Look up a reference online

With the caret in an entry of a `.bib` file, or on a key in a `\cite`, choose *Maintenance ▸ Look Up Reference Online…*.
Leaf asks Crossref about the entry's DOI, or arXiv about its arXiv number, and shows where the entry differs: a wrong year
or page, a missing author, a retraction or erratum, or a paper that has been published since. An entry with an arXiv number
and no journal, or with no number, is also searched for at Crossref by its title and authors. Tick what to take over. ⌘Z undoes it.

Leaf sends only that number, or the title and authors, and only when you choose this.

Formulas come in LaTeX, however the publisher wrote them, and are tried in your document first. If one needs a package that isn't
loaded, such as `amssymb`, Leaf adds it along with the change. A formula of yours that prints the same stays as you wrote it.

## Write out the bibliography

Some journals want the references inside the `.tex` file. *Maintenance ▸ Write Out Bibliography…* replaces `\bibliography{…}`
with a `thebibliography` that has a `\bibitem` for each reference. Leaf tries it on a hidden copy first and goes ahead only
if the text of every page stays the same. The `.bib` file stays in the project and the old command stays as a comment, but the
document no longer reads the file. ⌘Z brings it back.

biblatex can't print `\bibitem`s. For a document that uses it, Leaf switches to natbib in the closest style, so the
references and citations look a little different.

## Change how it looks

The palette beside the file name, or *View ▸ Appearance*, has the theme (light, dark or matching macOS), eight color
schemes, the background, the font and its weight. Each scheme's name is shown in its
own colors; *Settings* (⌘,) shows each as a small page. ⌘+ and ⌘− change the text size.

<img src="guide/themes.png" width="100%" alt="The eight color schemes in light: Classic, Paper, Seaside, Coral, Picnic, Fern, Blossom and Lavender">

The background can be *Opaque*, *Frosted*, *Light* or *Clear*. The last two show more of your desktop and read best over
a calm wallpaper.

*Settings* (⌘,) also has the margins and switches for line numbers, section lines, completion and the other aids. They
are all on at first.

## Shortcuts

| Do this | Keys |
|---|---|
| New project, new file | ⌘N, ⌥⌘N |
| Open a folder, open from Overleaf | ⌘O, ⇧⌘O |
| Save, sync now | ⌘S, ⇧⌘S |
| Typeset, show TeX's log | ⌘B, ⇧⌘L |
| Next, previous error or to-do | ⌘', ⇧⌘' |
| Jump between source and PDF | ⌘-click |
| Find, replace, find next | ⌘F, ⌥⌘F, ⌘G |
| Comment lines | ⌘/ |
| Add a comment for coauthors, track changes | ⇧⌘C, ⇧⌘A |
| Add a to-do, make a macro | ⌃⌘T, ⌃⌘M |
| Fold, unfold, unfold all | ⌥⌘←, ⌥⌘→, ⇧⌥⌘→ |
| Editor, both, PDF, separate windows | ⌥⌘1, ⌥⌘2, ⌥⌘3, ⌥⌘4 |
| Sidebar, Focus Mode | ⌃⌘S, ⇧⌘F |
| Text bigger, smaller, normal | ⌘+, ⌘−, ⌘0 |
| PDF bigger, smaller, fitted to the width, to the page | ⌥⌘+, ⌥⌘−, ⌥⌘0, ⌥⌘9 |
| Go to a page, present | ⌥⌘G, ⌥⌘P |
| Export the PDF | ⇧⌘E |
| Light or dark | ⌥⌘T |
| This guide | ⌘? |

## When something goes wrong

- **No PDF appears.** Open TeX's log with ⇧⌘L. If the wrong file is typeset, set the main file (right-click it in the
  sidebar).
- **⌘-click lands in the wrong place.** Typeset again. The PDF is older than your text.
- **A deleted file came back.** It was removed outside Leaf. Delete it in Leaf's sidebar instead.
- **A file never reaches Overleaf.** Files with the endings TeX uses for its own output, such as `.log`, `.out` and
  `.bbl`, stay on your Mac.

Still stuck? [Report a problem](https://github.com/subhophy/leaf/issues). Reports are public, so leave out anything
private.
