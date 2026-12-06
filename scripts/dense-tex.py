#!/usr/bin/env python3
"""PROBE ONLY: writes a long, dense, neutral LaTeX file: wrapped paragraphs full of
inline maths and macros, display maths, environments, sections, blank and spaced lines."""
import random, sys
random.seed(7)
cmds = [r"\alpha", r"\beta_{k}", r"\hat{H}", r"\mathcal{O}(n^2)", r"\langle\psi|\phi\rangle", r"\frac{1}{2}",
        r"\sum_{i=1}^{N}", r"\int_0^\infty", r"\mathbb{R}^d", r"\nabla\cdot\mathbf{E}", r"\otimes", r"\dagger",
        r"\operatorname{tr}", r"\left(x+\tfrac{i}{m}\right)", r"\sqrt{2\pi}", r"e^{-\lambda t}", r"\partial_\mu"]
words = "the operator acts on states and the spectrum follows from a short computation with commutators".split()
def inline(): return "$" + " ".join(random.choice(cmds) for _ in range(random.randint(2, 6))) + "$"
def para():
    out = []
    for _ in range(random.randint(25, 70)):
        r = random.random()
        out.append(inline() if r < 0.3 else (r"\textbf{" + random.choice(words) + "}" if r < 0.35 else random.choice(words)))
    return " ".join(out)
lines = [r"\documentclass[11pt]{article}", r"\usepackage{amsmath,amssymb}", r"\begin{document}", ""]
n = int(sys.argv[2]) if len(sys.argv) > 2 else 3000
s = 0
while len(lines) < n:
    s += 1
    lines += ["", rf"\section{{Part {s}: {random.choice(words).title()} {random.choice(words)}}}\label{{sec:{s}}}"]
    for _ in range(random.randint(3, 8)):
        k = random.random()
        if k < 0.5: lines.append(para())
        elif k < 0.7: lines += [r"\begin{equation}", "  " + " + ".join(random.choice(cmds) for _ in range(8)), r"\end{equation}"]
        elif k < 0.85: lines += [r"\begin{align}"] + ["  " + inline()[1:-1] + r" &= " + inline()[1:-1] + r" \\" for _ in range(3)] + [r"\end{align}"]
        else: lines.append("")
lines.append(r"\end{document}")
open(sys.argv[1], "w").write("\n".join(lines) + "\n")
