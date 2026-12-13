#!/usr/bin/env python3
"""Make large throw-away projects from Examples/sample-paper, to stress Leaf (see Bench.swift).

    python3 scripts/make-stress-projects.py /tmp/leaf-stress

Each copy of the sample's body gets its own labels, so the projects typeset cleanly:
  paper        one main.tex of about 700 lines (14 pages), the size of a usual paper, to check
               that what helps huge projects costs nothing on everyday ones
  papers/      four more such papers, for the bench's several-windows phase
               (-LeafExtraProjects OUT/papers)
  lines-10k    one main.tex of about 10,000 lines
  lines-50k    one main.tex of about 50,000 lines
  long-lines   every paragraph on one line, and one line of about 100,000 characters
  many-files   main.tex -> 10 parts -> 300 chapters (\\input chains), a 5,000-entry refs.bib, and in
               every chapter a figure (120 PNG, PDF and JPG images, some of them large) and a table
               (every tenth a 150-row longtable)
JPG images need macOS's sips; elsewhere they are left out.
"""
import os, pathlib, random, re, shutil, struct, subprocess, sys, zlib

SAMPLE = pathlib.Path(__file__).resolve().parent.parent / "Examples" / "sample-paper"
main = (SAMPLE / "main.tex").read_text()
head, rest = main.split("\\maketitle\n", 1)
body, tail = rest.split("\\bibliographystyle", 1)
head += "\\maketitle\n"
tail = "\\bibliographystyle" + tail


def copy(k):
    """The body with its labels and references made unique to copy k."""
    return re.sub(r"(\\(?:label|ref|eqref)\{)([^}]*)\}", rf"\g<1>\g<2>-{k}}}", body)


def joined(text):
    """Each paragraph on one line (comment lines dropped, so nothing after them is commented out)."""
    lines = [l for l in text.splitlines() if not l.lstrip().startswith("%")]
    return "\n\n".join(" ".join(l.strip() for l in p.splitlines()) for p in "\n".join(lines).split("\n\n")) + "\n"


def png(w, h, noise=False):
    """A w x h RGB image: random pixels (large, as a photo) or a smooth pattern (small, as a plot)."""
    if noise:
        rows = b"".join(b"\0" + os.urandom(3 * w) for _ in range(h))
    else:
        rows = b"".join(b"\0" + bytes(v for x in range(w) for v in ((x * 255) // w, (y * 255) // h, ((x ^ y) & 255)))
                        for y in range(h))
    def chunk(kind, data):
        return struct.pack(">I", len(data)) + kind + data + struct.pack(">I", zlib.crc32(kind + data))
    return (b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", struct.pack(">IIBBBBB", w, h, 8, 2, 0, 0, 0))
            + chunk(b"IDAT", zlib.compress(rows)) + chunk(b"IEND", b""))


def pdf(k):
    """A one-page vector drawing: a frame, bars of varying height and a curve."""
    rnd = random.Random(k)
    bars = "".join(f"{0.2 + 0.6 * rnd.random():.2f} 0.4 0.7 rg {20 + 25 * i} 20 18 {rnd.randint(20, 140)} re f\n" for i in range(10))
    curve = "0 0 0 RG 1 w 20 100 m " + " ".join(f"{20 + 26 * i} {100 + rnd.randint(-60, 60)} l" for i in range(1, 11)) + " S\n"
    stream = ("0.5 w 5 5 270 170 re S\n" + bars + curve).encode()
    objs = [b"<< /Type /Catalog /Pages 2 0 R >>", b"<< /Type /Pages /Kids [3 0 R] /Count 1 >>",
            b"<< /Type /Page /Parent 2 0 R /MediaBox [0 0 280 180] /Contents 4 0 R >>",
            b"<< /Length %d >>\nstream\n" % len(stream) + stream + b"endstream"]
    out, offsets = b"%PDF-1.4\n", []
    for i, o in enumerate(objs, 1):
        offsets.append(len(out))
        out += b"%d 0 obj\n" % i + o + b"\nendobj\n"
    xref = len(out)
    out += b"xref\n0 %d\n0000000000 65535 f \n" % (len(objs) + 1) + b"".join(b"%010d 00000 n \n" % o for o in offsets)
    return out + b"trailer\n<< /Size %d /Root 1 0 R >>\nstartxref\n%d\n%%%%EOF\n" % (len(objs) + 1, xref)


def images(d, n):
    """n images in d/figures, a third each PNG, PDF and JPG; every tenth PNG and JPG large. Their names."""
    (d / "figures").mkdir(parents=True, exist_ok=True)
    jpg = shutil.which("sips") is not None
    names = []
    for k in range(n):
        kind = ["png", "pdf", "jpg"][k % 3]
        name = f"figures/fig{k:03}.{kind}"
        if kind == "pdf":
            (d / name).write_bytes(pdf(k))
        else:
            big = k % 10 < 3
            source = d / (name if kind == "png" else name + ".png")
            source.write_bytes(png(2400, 1600, noise=True) if big else png(320, 200))
            if kind == "jpg":
                if not jpg:
                    source.unlink()
                    continue
                subprocess.run(["sips", "-s", "format", "jpeg", str(source), "--out", str(d / name)], check=True,
                               stdout=subprocess.DEVNULL)
                source.unlink()
        names.append(name)
    return names


def table(k, rows):
    """A tabular of numbers, or for many rows a longtable that breaks across pages."""
    cells = lambda r: " & ".join(f"${(r * 7 + c * k) % 97}.{(r + c) % 10}$" for c in range(5))
    body = "".join(f"  {r} & {cells(r)} \\\\\n" for r in range(rows))
    head = "  $n$ & $a$ & $b$ & $c$ & $d$ & $e$ \\\\ \\hline\n"
    if rows > 40:
        return (f"\\begin{{longtable}}{{r|rrrrr}}\n\\caption{{Values, run {k}}}\\label{{tab:{k}}} \\\\\n"
                + head + "\\endhead\n" + body + "\\end{longtable}\n")
    return (f"\\begin{{table}}[ht]\n\\centering\n\\begin{{tabular}}{{r|rrrrr}}\n" + head + body
            + f"\\end{{tabular}}\n\\caption{{Values, run {k}}}\\label{{tab:{k}}}\n\\end{{table}}\n")


def figure(k, name):
    return (f"\\begin{{figure}}[ht]\n\\centering\n\\includegraphics[width=0.6\\linewidth]{{{name}}}\n"
            f"\\caption{{Image {k}.}}\\label{{fig:img{k}}}\n\\end{{figure}}\n")


def project(out, name, files):
    """Write a project; `files` maps paths to text, or is a function of the folder (which may write
    images there first) that returns that map."""
    d = out / name
    shutil.rmtree(d, ignore_errors=True)
    d.mkdir(parents=True)
    files = files(d) if callable(files) else files
    for rel, text in files.items():
        (d / rel).parent.mkdir(parents=True, exist_ok=True)
        (d / rel).write_text(text)
    if "refs.bib" not in files:
        shutil.copy(SAMPLE / "refs.bib", d / "refs.bib")
    print(f"{name}: {sum(t.count(chr(10)) for t in files.values())} lines in {len(files)} files")


def bib(n):
    entry = ("@article{{ref{k},\n  author  = {{A. Author and B. Writer}},\n"
             "  title   = {{On the spectrum of model operator {k}}},\n  journal = {{Journal of Examples}},\n"
             "  volume  = {{{v}}},\n  pages   = {{{p}--{q}}},\n  year    = {{{y}}}\n}}\n\n")
    real = (SAMPLE / "refs.bib").read_text()
    return real + "\n" + "".join(entry.format(k=k, v=1 + k % 90, p=k, q=k + 9, y=1950 + k % 75) for k in range(n))


def main_with(text):
    return head + text + tail


out = pathlib.Path(sys.argv[1] if len(sys.argv) > 1 else "/tmp/leaf-stress")
per = body.count("\n")
for name in ["paper"] + [f"papers/paper-{k}" for k in range(2, 6)]:
    project(out, name, {"main.tex": main_with("".join(copy(k) for k in range(15)))})
project(out, "lines-10k", {"main.tex": main_with("".join(copy(k) for k in range(10_000 // per + 1)))})
project(out, "lines-50k", {"main.tex": main_with("".join(copy(k) for k in range(50_000 // per + 1)))})
long_line = " ".join(joined(copy(1000 + k)).replace("\n\n", " ").strip() for k in range(60))
project(out, "long-lines", {"main.tex": main_with("".join(joined(copy(k)) for k in range(200)) + "\n" + long_line + "\n\n")})
def many_files(d):
    names = images(d, 120)
    files = {"main.tex": main_with("".join(f"\\input{{parts/part{p:02}}}\n" for p in range(10))
                                   + "\\nocite{ref1,ref2,ref3}\n").replace("\\usepackage{tikz}", "\\usepackage{tikz,graphicx,longtable}"),
             "refs.bib": bib(5000)}
    for p in range(10):
        files[f"parts/part{p:02}.tex"] = f"\\part{{Part {p}}}\n" + "".join(
            f"\\input{{chapters/ch{p:02}-{c:02}}}\n" for c in range(30))
        for c in range(30):
            k = p * 30 + c
            files[f"chapters/ch{p:02}-{c:02}.tex"] = (copy(k) + table(k, 150 if k % 10 == 0 else 12)
                                                      + figure(k, names[k % len(names)]))
    return files


project(out, "many-files", many_files)
