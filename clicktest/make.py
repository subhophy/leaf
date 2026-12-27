"""Make the variety documents: each ¤ becomes a made-up word and each ¢ a number that occurs once in its project,
so the true source line of anything printed is the line its word is on. Usage: python3 make.py OUT [SEED]"""
import random, re, sys, pathlib
out = pathlib.Path(sys.argv[1]); here = pathlib.Path(__file__).parent / 'templates'
rnd = random.Random(int(sys.argv[2]) if len(sys.argv) > 2 else 7); used = set()
def word():
    while True:
        w = ''.join(rnd.choice('b d f g k l m n p r s t v z br dr fl gr kl pl st tr ff'.split()) + rnd.choice('aeiou') for _ in range(3)) + rnd.choice('nrskmt')
        if w not in used and 'fi' not in w[:2]: used.add(w); return w
def number():
    while True:
        n = str(rnd.randrange(1101, 9899))
        if n not in used: used.add(n); return n
COMMON = 'the and of a to in that is for with as on this which are by from it we then also where has not all can one more state space group value'.split()
def paragraphs(n):
    """Source lines that break anywhere, so printed lines and source lines never agree."""
    t = []
    for _ in range(n):
        for _ in range(rnd.randrange(3, 8)):
            k = rnd.randrange(5, 16)
            l = [rnd.choice(COMMON) for _ in range(k)]
            for _ in range(2): l[rnd.randrange(k)] = '¤'
            if rnd.random() < .2: l[rnd.randrange(k)] = '$x_{¢} \\le y$'
            t.append(' '.join(l))
        t[-1] += '.'; t.append('')
    return '\n'.join(t)
def repeats():
    """Passages that read the same but for one word or number each, over many pages."""
    t = []
    for i in range(60):
        t += ['For every state in the space of the group we have the usual relation, by the same argument',
              'as before, where ¤ stands for the one thing that is new.',
              '\\begin{equation}', '  H_{ab} = \\sum_{k} \\alpha_k \\left( \\frac{x_k}{¢} + \\beta \\right) + O(\\epsilon^2)', '\\end{equation}']
        if i % 3 == 0: t += ['\\begin{theorem}', 'Let $G$ be a group of the usual kind.', 'Then $G$ is ¤ and', 'the relation above holds.', '\\end{theorem}']
        if i % 5 == 0: t += ['\\begin{table}', '\\centering', '\\begin{tabular}{lrr}'] + ['¤ & ditto & 1.00 \\\\', 'same & 2.00 & ¢ \\\\'] * 3 + ['\\end{tabular}', '\\caption{The same table for ¤ again.}', '\\end{table}']
        if i % 4 == 0: t += ['\\begin{align}', '  a_1 &= b + ¢ \\\\', '  a_1 &= b + ¢ \\\\', '  a_1 &= b + ¢', '\\end{align}']
        if i % 10 == 0: t += ['\\section{Same again ¤}']
        t += ['']
    return '\n'.join(t)
def fill(t):
    for n in sorted(set(re.findall('§\\d', t))): t = t.replace(n, word())
    t = t.replace('%LONGROWS', '\n'.join('¤ & ditto & ¢ \\\\' for _ in range(70))).replace('%PARAGRAPHS', '\n' + paragraphs(9)).replace('%REPEATS', repeats())
    return re.sub('[¤¢]', lambda m: word() if m[0] == '¤' else number(), t)
IMG = '\\documentclass[border=4pt]{standalone}\\begin{document}\\begin{tabular}{c}%s\\\\ and some words\\end{tabular}\\end{document}\n'
for name in 'article book twocolumn beamer scripts luascripts ams revtex biblatex biblatexnumeric repeats citing citingnumeric boxes turned pages'.split():
    d = out / name; d.mkdir(parents=True, exist_ok=True)
    main = fill((here / (name.replace('numeric', '') + '.tex')).read_text())
    if name.endswith('numeric'): main = main.replace('style=authoryear', 'style=numeric').replace('[authoryear]', '[numbers]')
    (d / 'main.tex').write_text(main)
    if 'refs}' in main: (d / 'refs.bib').write_text(fill((here / 'refs.bib').read_text()))
    if 'many.bib}' in main: (d / 'many.bib').write_text(fill((here / 'many.bib').read_text()))
    if name == 'book':
        (d / 'chapters').mkdir(exist_ok=True)
        for c in ('first', 'second'): (d / 'chapters' / (c + '.tex')).write_text(fill((here / (c + '.tex')).read_text()))
    for w in re.findall(r'\{(img\w+)\}', main): (d / (w + '.src')).write_text(IMG % w)      # build to <w>.pdf
