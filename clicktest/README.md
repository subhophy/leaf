Made-up documents that try Cmd-click on many kinds of LaTeX. All words are invented.
- `python3 make.py OUT [SEED]` writes one folder per document; its first line names the engine, and biber where it needs it. Another seed gives other words and numbers.
- Build each `img….src` to `img….pdf` (pdflatex, output name img…), then `main.tex` with -synctex=1 (and biber) until it settles.
- `click.swift` + Leaf's PDF sources, TeXText, Shell, FileNode and FileMoves: `click OUT/article` prints each wrong click and the count; `-v` also the source words not found in the PDF.
