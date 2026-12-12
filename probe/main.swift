import Foundation

var failures = 0, total = 0
func check(_ label: String, _ got: Any, _ want: Any) {
    total += 1
    let ok = "\(got)" == "\(want)"
    if !ok { failures += 1 }
    print(ok ? "PASS" : "FAIL", label, ok ? "" : "\n   got:  \(got)\n   want: \(want)")
}

// MARK: - A small project

let mainText = #"""
\documentclass{article}
\usepackage[utf8]{inputenc}
\usepackage{amsmath,amssymb}
\usepackage{macros}
\input{defs}
\newcommand{\cA}{\mathcal{A}}
\begin{document}
\input{chapter}
The bound is
\begin{equation}
  E_0 \le \left\langle \psi \middle| \hat{H} \middle| \psi \right\rangle,
\end{equation}
and $\left\langle \phi \middle| \hat{H} \middle| \phi \right\rangle \ge E_0$, while
$\left\langle n \middle| \hat{H} \middle| m \right\rangle$ and
$\left\langle 0 \middle| \hat{a} \middle| 1 \right\rangle$ are matrix elements.
% $\left\langle \chi \middle| \hat{H} \middle| \chi \right\rangle$ in a comment
Unspaced $\left\langle\phi\middle|\hat{H}\middle|\phi\right\rangle$ too.
Trace: $\operatorname{Tr}\rho = 1$ and $\operatorname{Tr} \sigma$.
Space $\mathcal{H}x$ and $\mathcal{H}$ here, and in text \mathcal{H} word, $\mathcal{H}\otimes\mathcal{H}$.
\begin{verbatim}
\mathcal{H} in verbatim
\end{verbatim}
\[ \frac{\partial f}{\partial x} + \frac{\partial g}{\partial t} = \frac{\partial^2 f}{\partial x^2} \]
$[\hat{A}, \hat{B}] = i\hbar$ and $[\hat{X}, \hat{P}] = i\hbar$, $\sqrt{\hbar\omega}$ and $\hbar\omega$.
$|\psi\rangle$ and $|\phi\rangle$ and $\langle a | a \rangle$ and $\langle \psi | \chi \rangle$.
In the Hilbert space we work. Also the Hilbert space is complete. And theHilbert space.
$\begin{pmatrix} a & b \\ c & d \end{pmatrix}$ vs $\begin{pmatrix} a & b \\ c & e \end{pmatrix}$
$$ x^2 + y^2 $$ and $x^2 + y^2$ and $x$.
\end{document}
"""#
let main = Promote.Source(file: "main.tex", text: mainText)
let macros = Promote.Source(file: "macros.sty", text: #"""
\newcommand{\cB}{\mathcal{B}}
\newcommand{\expect}[1]{\left\langle #1 \middle| \hat{H} \middle| #1 \right\rangle}
\newcommand{\Hil}{\mathcal{H}}
\DeclareMathOperator{\Det}{det}
\newcommand{\pd}[2]{\frac{\partial #1}{\partial #2}}
\newcommand*{\opt}[2][x]{#1^{#2}}
\renewcommand\baz{q}
\def\pair#1#2{(#1,#2)}
\DeclareMathOperator*{\argmax}{arg\,max}
\providecommand{\empt}{}
\newcommand{\mel}[3]{\left\langle #1 \middle| #2 \middle| #3 \right\rangle}
"""#)  // no trailing newline on purpose
let defs = Promote.Source(file: "defs.tex", text: "\\newcommand{\\R}{\\mathbb{R}}\n")
let chapter = Promote.Source(file: "chapter.tex", text: "More: $\\mathcal{H}$ and $\\left\\langle \\xi \\middle| \\hat{H} \\middle| \\xi \\right\\rangle$.\n")
let sources = [main, macros, defs, chapter]
let ns = main.ns

func range(_ s: String, nth: Int = 0) -> NSRange {
    var r = ns.range(of: s)
    for _ in 0..<nth { r = ns.range(of: s, range: NSRange(location: NSMaxRange(r), length: ns.length - NSMaxRange(r))) }
    return r
}
func select(_ s: String, nth: Int = 0) -> Promote.Place? {
    TeXAtom.run(TeXAtom.read(main.text), covering: range(s, nth: nth)).map { Promote.Place(source: main, atoms: $0) }
}
func describe(_ cs: [Promote.Copy]) -> [String] { cs.map { "\($0.place.source.file):\($0.line):+\($0.extra)" } }
func lgg(_ sel: Promote.Place, _ cs: [Promote.Copy]) -> Promote.Pattern {
    cs.reduce(Promote.Pattern(sel)) { $0.adding($1.place) ?? $0 }
}

// MARK: - 1. Expectation value, its copies and generalisations
do {
    let sel = select(#"\left\langle \psi \middle| \hat{H} \middle| \psi \right\rangle"#)!
    let copies = Promote.copies(of: sel, in: sources)
    check("1 copies", describe(copies), ["chapter.tex:1:+1", "main.tex:13:+1", "main.tex:17:+1", "main.tex:14:+2", "main.tex:15:+3"])
    let byLine = Dictionary(uniqueKeysWithValues: copies.map { ("\($0.place.source.file):\($0.line)", $0) })
    var p = Promote.Pattern(sel)
    check("1 no copies", p.body, #"\left\langle \psi \middle| \hat{H} \middle| \psi \right\rangle"#)
    p = p.adding(byLine["main.tex:13"]!.place)!
    check("1 lgg two", p.body, #"\left\langle #1 \middle| \hat{H} \middle| #1 \right\rangle"#)
    check("1 call sel", p.call("expect", copy: 0), #"\expect{\psi}"#)
    check("1 call copy", p.call("expect", copy: 1), #"\expect{\phi}"#)
    let unspaced = p.adding(byLine["main.tex:17"]!.place)!
    check("1 unspaced copy keeps body", unspaced.body, p.body)
    check("1 unspaced call", unspaced.call("expect", copy: 2), #"\expect{\phi}"#)
    let other = p.adding(byLine["chapter.tex:1"]!.place)!
    check("1 other file", other.call("expect", copy: 2), #"\expect{\xi}"#)
    let p3 = p.adding(byLine["main.tex:14"]!.place)!
    check("1 lgg three", p3.body, #"\left\langle #1 \middle| \hat{H} \middle| #2 \right\rangle"#)
    check("1 call n m", p3.call("mel", copy: 2), #"\mel{n}{m}"#)
    check("1 call psi psi", p3.call("mel", copy: 0), #"\mel{\psi}{\psi}"#)
    let p4 = p3.adding(byLine["main.tex:15"]!.place)!
    check("1 lgg four", p4.body, #"\left\langle #1 \middle| \hat{#2} \middle| #3 \right\rangle"#)
    check("1 call 0 a 1", p4.call("mel", copy: 3), #"\mel{0}{a}{1}"#)
    let forced = Promote.Pattern(sel).forcing([sel.atoms[2].range.location])
    check("1 click psi makes both #1", forced.body, #"\left\langle #1 \middle| \hat{H} \middle| #1 \right\rangle"#)
    let hat = sel.atoms[5].range.location        // \hat
    check("1 click hat", Promote.Pattern(sel).forcing([hat]).body, #"\left\langle \psi \middle| #1{H} \middle| \psi \right\rangle"#)
    let group = sel.atoms[6].range.location      // {H}
    check("1 click {H}", p4.forcing([group]).body, p4.body)
    check("1 comment copy ignored", copies.contains { $0.line == 16 }, false)
}

// MARK: - 2. Partial derivatives, commutators, kets, roots
do {
    let sel = select(#"\frac{\partial f}{\partial x}"#)!
    let copies = Promote.copies(of: sel, in: sources)
    check("2 pd copies (squares differ too much)", describe(copies), ["main.tex:23:+2"])
    let p = lgg(sel, Array(copies.prefix(1)))
    check("2 pd body", p.body, #"\frac{\partial #1}{\partial #2}"#)
    check("2 pd call", p.call("pd", copy: 1), #"\pd{g}{t}"#)

    let comm = select(#"[\hat{A}, \hat{B}]"#)!
    let cc = Promote.copies(of: comm, in: sources)
    check("2 commutator copies", describe(cc), ["main.tex:24:+2"])
    let cp = lgg(comm, cc)
    check("2 commutator body", cp.body, #"[\hat{#1}, \hat{#2}]"#)
    check("2 commutator call", cp.call("comm", copy: 1), #"\comm{X}{P}"#)

    let ket = select(#"|\psi\rangle"#)!
    let kc = Promote.copies(of: ket, in: sources)
    check("2 ket copies", describe(kc), ["main.tex:25:+1", "main.tex:25:+1", "main.tex:25:+1"])
    check("2 ket body", lgg(ket, kc).body, #"|#1\rangle"#)

    let br = select(#"\langle a | a \rangle"#)!
    let bc = Promote.copies(of: br, in: sources)
    check("2 braket copies (not the \\left\\langle ones)", describe(bc), ["main.tex:25:+2"])
    check("2 braket same slot alone", Promote.Pattern(br).forcing([br.atoms[1].range.location]).body, #"\langle #1 | #1 \rangle"#)
    check("2 braket body", lgg(br, bc).body, #"\langle #1 | #2 \rangle"#)

    let hw = select(#"\hbar\omega"#)!        // inside \sqrt{…}
    let hc = Promote.copies(of: hw, in: sources)
    check("2 inside group copies", describe(hc), ["main.tex:24:+0"])
    check("2 inside group call", lgg(hw, hc).call("E", copy: 0), #"\E"#)
}

// MARK: - 3. Letters, operators, seams, places to skip
do {
    let h = select(#"\mathcal{H}"#)!
    let hc = Promote.copies(of: h, in: sources)
    check("3 H copies (not verbatim, not definitions)", describe(hc),
          ["chapter.tex:1:+0", "main.tex:19:+0", "main.tex:19:+0", "main.tex:19:+0", "main.tex:19:+0"])
    let hp = lgg(h, hc)
    check("3 call before letter", hp.call("cH", copy: 0), #"\cH "#)
    check("3 call before $", hp.call("cH", copy: 2), #"\cH"#)
    check("3 call in text before space", hp.call("cH", copy: 3), #"\cH{}"#)
    check("3 call before \\otimes", hp.call("cH", copy: 4), #"\cH"#)
    let alldefs = sources.flatMap(Promote.definitions)
    check("3 existing \\Hil", alldefs.first { $0.arity == 0 && $0.key == hp.body.filter { !$0.isWhitespace } }?.name ?? "-", "Hil")
    check("3 habit name", Promote.suggestedName(for: hp.body, definitions: alldefs), "cH")
    check("3 fallback name", Promote.suggestedName(for: hp.body, definitions: []), "cH")
    check("3 bb fallback", Promote.suggestedName(for: #"\mathbb{C}"#, definitions: []), "bbC")
    check("3 bb habit (\\R)", Promote.suggestedName(for: #"\mathbb{C}"#, definitions: alldefs), "C")
    check("3 frak", Promote.suggestedName(for: #"\mathfrak{g}"#, definitions: []), "frakg")
    check("3 no obvious name", Promote.suggestedName(for: #"\left\langle #1 \right\rangle"#, definitions: alldefs), "")

    let tr = select(#"\operatorname{Tr}"#)!
    let tc = Promote.copies(of: tr, in: sources)
    check("3 Tr copies", describe(tc), ["main.tex:18:+0"])
    check("3 Tr name", Promote.suggestedName(for: lgg(tr, tc).body, definitions: alldefs), "Tr")
    check("3 Tr call before \\rho", lgg(tr, tc).call("Tr", copy: 0), #"\Tr"#)
    check("3 starred op name", Promote.suggestedName(for: #"\operatorname*{argmin}"#, definitions: []), "argmin")
    check("3 op with spacing has no name", Promote.suggestedName(for: #"\operatorname*{arg\,max}"#, definitions: []), "")
}

// MARK: - 4. Text, environments, displays, limits
do {
    let t = select("the Hilbert space")!
    let tc = Promote.copies(of: t, in: sources)
    check("4 text copies (not theHilbert)", describe(tc), ["main.tex:26:+0"])
    check("4 text body", lgg(t, tc).body, "the Hilbert space")
    check("4 text call before space", lgg(t, tc).call("hs", copy: 0), #"\hs{}"#)

    let m = select(#"\begin{pmatrix} a & b \\ c & d \end{pmatrix}"#)!
    let mc = Promote.copies(of: m, in: sources)
    check("4 matrix copies", describe(mc), ["main.tex:27:+1"])
    check("4 matrix body", lgg(m, mc).body, #"\begin{pmatrix} a & b \\ c & #1 \end{pmatrix}"#)

    let x = select("x^2 + y^2")!
    let xc = Promote.copies(of: x, in: sources)
    check("4 display copies", describe(xc), ["main.tex:28:+0"])
    check("4 x alone isn't a copy (empty argument)", xc.contains { $0.place.range.length < 3 }, false)

    check("4 cut through a group", select(#"\hat{H"#) == nil, true)
    check("4 cut start of group", TeXAtom.run(TeXAtom.read(main.text), covering: NSRange(location: range(#"{\partial f}"#).location + 1, length: 10)) == nil, false)
}

// MARK: - 5. Definitions, files, placement
do {
    let d = sources.flatMap(Promote.definitions).map { "\($0.name)/\($0.arity)/\($0.file)/\($0.key)" }
    check("5 definitions", d, [
        #"cA/0/main.tex/\mathcal{A}"#, #"cB/0/macros.sty/\mathcal{B}"#,
        #"expect/1/macros.sty/\left\langle#1\middle|\hat{H}\middle|#1\right\rangle"#,
        #"Hil/0/macros.sty/\mathcal{H}"#, #"Det/0/macros.sty/\operatorname{det}"#,
        #"pd/2/macros.sty/\frac{\partial#1}{\partial#2}"#, "opt/2/macros.sty/#1^{#2}", "baz/0/macros.sty/q",
        "pair/2/macros.sty/(#1,#2)", #"argmax/0/macros.sty/\operatorname*{arg\,max}"#, "empt/0/macros.sty/",
        #"mel/3/macros.sty/\left\langle#1\middle|#2\middle|#3\right\rangle"#, #"R/0/defs.tex/\mathbb{R}"#])
    check("5 preamble files", Promote.preambleFiles(main: main, in: sources), ["main.tex", "macros.sty", "defs.tex"])
    let ins = Promote.insertion(of: #"\newcommand{\x}{y}"#, in: main, isMain: true)
    check("5 main: after last definition", ns.substring(to: ins.at).components(separatedBy: "\n").count, 7)
    let bare = Promote.Source(file: "b.tex", text: "\\documentclass{article}\n\\usepackage[utf8]{inputenc}\n\\usepackage{amsmath}\n\\begin{document}\nx\n\\end{document}\n")
    let ib = Promote.insertion(of: "D", in: bare, isMain: true)
    check("5 main: after last package", (bare.ns.substring(to: ib.at) as String).hasSuffix("{amsmath}\n"), true)
    let classOnly = Promote.Source(file: "c.tex", text: "\\documentclass{article}\n\\begin{document}\nx\n\\end{document}")
    check("5 main: after class", Promote.insertion(of: "D", in: classOnly, isMain: true).at, 24)
    check("5 sty without newline", Promote.insertion(of: "D", in: macros, isMain: false).text, "\nD\n")
    check("5 sty at end", Promote.insertion(of: "D", in: macros, isMain: false).at, macros.ns.length)
    let emptySty = Promote.Source(file: "e.sty", text: "")
    check("5 empty file", Promote.insertion(of: "D", in: emptySty, isMain: false).text, "D\n")
}

// MARK: - 6. Names
do {
    let names = ProjectNames(files: ["main.tex"], dict: ["H": .init(text: "LaTeX"), "braket": .init(text: "braket"),
                                                         "par": .init(text: "TeX"), "foo": .init(text: "main.tex")])
    let d = sources.flatMap(Promote.definitions)
    func problem(_ n: String) -> String { Promote.problem(with: n, names: names, definitions: d) ?? "nil" }
    check("6 free", problem("expectH"), "nil")
    check("6 empty", problem(""), "")
    check("6 end", problem("endstate"), "LaTeX doesn't allow names starting with “end”")
    check("6 relax", problem("relax"), "LaTeX doesn't allow this name")
    check("6 kernel", problem("H"), "Already a LaTeX command")
    check("6 primitive", problem("par"), "A TeX primitive")
    check("6 package", problem("braket"), "Already defined by the braket package")
    check("6 project (index)", problem("foo"), "Already defined in main.tex")
    check("6 project (scan)", problem("cB"), "Already defined in macros.sty")
    check("6 digits", problem("x2"), "Use letters only")
    check("6 at sign", problem("my@cmd"), "Use letters only")
    check("6 unicode", problem("ψ"), "Use letters only")
}

// MARK: - 7. Typing an expansion suggests the macro
do {
    let all = Dictionary(grouping: sources.flatMap(Promote.definitions).compactMap(Promote.Expansion.init), by: \.first)
    func offer(_ line: String) -> [String] {
        let text = ("x\n" + line + "\n") as NSString
        let caret = 2 + (line as NSString).length
        return Promote.expansions(all, at: caret, in: text, nameEnd: caret).map { "\($0.insert)@\($0.caret)" }
    }
    func names(_ line: String) -> [String] { offer(line).map { String($0.prefix { $0 != "@" }) } }
    check("7 just started", Set(names(#"E = \left\lan"#)), Set([#"\expect{}"#, #"\mel{}{}{}"#]))
    check("7 caret in first empty argument", offer(#"\left\lan"#).first { $0.hasPrefix(#"\expect"#) } ?? "-", #"\expect{}@8"#)
    check("7 argument known", names(#"E = \left\langle \psi \midd"#).contains(#"\expect{\psi}"#), true)
    check("7 argument known, unspaced", names(#"\left\langle\psi\middle|\hat"#).contains(#"\expect{\psi}"#), true)
    check("7 conflicting repeat rules out expect", names(#"\left\langle \psi \middle| \hat{H} \middle| \phi \righ"#), [#"\mel{\psi}{\hat{H}}{\phi}"#])
    check("7 one command alone: nothing", names(#"\lan"#), [])
    check("7 inside an open group", names(#"\sqrt{\left\langle \psi \midd"#).contains(#"\expect{\psi}"#), true)
    check("7 pd across open group", offer(#"$\frac{\partial f}{\par"#), [#"\pd{f}{}@7"#])
    check("7 pd first group", offer(#"\frac{\par"#), [#"\pd{}{}@4"#])
    check("7 operator typed whole, then \\rho", names(#"\operatorname{det}\rh"#), [#"\Det"#])
    check("7 Hil from \\mathcal{H}\\ot", offer(#"\mathcal{H}\ot"#), [#"\Hil@7"#])
    check("7 whole body then a command", Promote.expansions(all, at: 2 + 14, in: ("x\n\\mathcal{H}\\ot\n" as NSString), nameEnd: 2 + 14).first.map { "\($0.range)" } ?? "-", "{2, 11}")
    check("7 full expectation typed, then \\le", names(#"\left\langle \psi \middle| \hat{H} \middle| \psi \right\rangle \le"#).contains(#"\expect{\psi}"#), true)
    check("7 wrong letter", names(#"\mathcal{K}\ot"#), [])
    check("7 in a comment", names(#"% \left\langle \psi \midd"#).isEmpty, true)
    check("7 range starts at \\left", Promote.expansions(all, at: 2 + 13, in: ("x\nE = \\left\\lan\n" as NSString), nameEnd: 2 + 13).first?.range.location ?? -1, 6)
}

print("\n\(total - failures)/\(total) passed")
exit(failures == 0 ? 0 : 1)
