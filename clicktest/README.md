Made-up documents that try Cmd-click on many kinds of LaTeX. All words are invented.
- `python3 make.py OUT` writes one folder per document; its first line names the engine.
- Build each `img….src` to `img….pdf` (pdflatex, output name img…), then `main.tex` with -synctex=1 until it settles.
- `click.swift` + Leaf's PDF, TeXText, TeXOutline, Shell, FileNode, FileMoves and Todos sources: `click OUT/article`.
