<p align="center">
  <img src="Resources/AppIcon.png" width="96" height="96" alt="">
</p>

<h1 align="center">Leaf</h1>

<p align="center">
  Leaf is a LaTeX editor for the Mac. It works offline and keeps your Overleaf projects in sync.
</p>

<p align="center">
  <img src="docs/leaf-light.png" width="49%" alt="Leaf in a light theme: files and outline, LaTeX source, and the PDF">
  <img src="docs/leaf-dark.png" width="49%" alt="The same window in a dark theme">
</p>

A Leaf project is just a folder on your Mac, so you can keep writing without any internet. Leaf typesets it with
the TeX distribution that you have installed. Once you link the folder to an Overleaf project, Leaf syncs the two
whenever you are online, and you can also edit the project together with others. A free Overleaf account is enough
for this.

New to Leaf? You can start with [the guide](docs/guide.md).

Leaf is an independent project and is not affiliated with Overleaf. It syncs through the same interface that
Overleaf's own web editor uses. This interface is not an official one, so sync can stop working if Overleaf changes
it. Hence, please keep backups of your work. If the owner of a project has a paid Overleaf plan, you can also sync it
through Overleaf's official [Git integration](docs/guide.md#sync-by-git).

## Install

1. Download [Leaf.zip](https://github.com/subhophy/leaf/releases/latest/download/Leaf.zip), unzip it, and move
   Leaf to Applications.
2. Open it. Leaf is not notarized by Apple, so macOS blocks it the first time. Go to System Settings ▸ Privacy &
   Security, click *Open Anyway*, and confirm.
3. To typeset, install a TeX distribution that includes `latexmk`, such as [MacTeX](https://tug.org/mactex/).

Leaf needs macOS 14 or later, on Apple silicon or Intel.

If a project has its own `latexmkrc`, Leaf asks before using it, because that file can run any program. Allow it
only for projects you trust.

## What it does

- Shows the source and the PDF side by side, or in separate windows. ⌘-click in one jumps to the same place in
  the other.
- Typesets with pdfLaTeX, XeLaTeX or LuaLaTeX. Errors are marked in the source, with a suggested fix when Leaf
  can work one out.
- Completes commands, environments, labels, citations and file names from your project.
- Edits live with others who have the project open on Overleaf. You see their carets and changes as they type,
  and Undo takes back only your own.
- Shows Overleaf's comments and tracked changes in the source. You can reply, resolve, accept and reject there.
- Lists the project's files, sections, theorems, equations and figures in the sidebar.
- Collects to-do notes, and turns repeated LaTeX into a macro.
- Has eight color themes, each in light and dark.

## How sync treats your files

- The file you have open is edited live. The project's other files sync when you save, when they change on
  Overleaf, and when you come back online.
- If a file changed on one side only, Leaf copies the change to the other side.
- If it changed on both sides, Leaf merges changes to different lines. When both sides changed the same lines, it
  shows the differences and asks which to keep.
- Leaf deletes a file on Overleaf only when you delete it in Leaf's sidebar and confirm. A file that goes missing
  any other way is downloaded again.
- A file deleted on Overleaf goes to the Trash on your Mac.
- A file you rename, or move to another folder, in Leaf's sidebar changes on Overleaf too.
- The finished PDF is uploaded after you typeset. If you use Leaf on two computers, Overleaf has the PDF of whichever
  typeset last.
- Files with the endings TeX uses for its own output, such as `.log` and `.bbl`,
  are not synced.

You sign in on Overleaf's own page. Leaf keeps the session cookie, and your Git token if you use one, in files that
only your account can read.
It has no account of its own and collects no data.

## What it doesn't do

- Typeset without a TeX installation.
- Run on Windows, Linux or iPad.

## Build it yourself

You need Apple's developer tools (Xcode, or `xcode-select --install`).

```sh
git clone https://github.com/subhophy/leaf.git
cd leaf
./scripts/make-app.sh
open build/Leaf.app
```

`Examples/sample-paper` is a small project to try it on.

## Change it

`main` is the stable version, and the download is built from it. `experimental` has the newest work.
[CONTRIBUTING.md](CONTRIBUTING.md) explains how the code is laid out and where to change common things, such as
the themes, the app's name and the way it syncs.

## License

[MIT](LICENSE). The fonts in `Resources/Fonts` have their own SIL Open Font License. Built with
[Claude](https://claude.ai).
