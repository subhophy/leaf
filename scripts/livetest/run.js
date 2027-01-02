// Editing live with simulated coauthors must lose nothing, and Undo must take back only one's own.
//   node scripts/livetest/run.js <Leaf.app>[,<second.app>] <seconds> <coauthors> [apart] [away] [kick] [refuse] [undo] [big] [port]
// Leaf types lines (`-LeafShare`, see Bench.swift) while the coauthors type words a letter at a time into the same
// lines; at the end editor, file and server must agree, with every line and word there once. `kick` cuts every
// connection now and then; `apart` gives the second copy a project folder of its own, as on another computer, and
// `away` takes its network for the middle third of the run; `refuse` has the server refuse three edits in a row, which hands
// the file to sync for a while; `undo` ends with undoing all that Leaf typed; `big` adds 20,000 lines to the file.
// LAG, DROP, KEEP and POLL go to server.js.
// The apps need bundle ids of their own that aren't signed in, so that your Leaf's settings and sign-in are left alone.
const { spawn, execFileSync: X } = require('child_process'),
  fs = require('fs'),
  path = require('path'),
  os = require('os'),
  crypto = require('crypto')
const [apps, secs, N, ...flags] = process.argv.slice(2),
  kick = flags.includes('kick'),
  undo = flags.includes('undo'),
  away = flags.includes('away'),
  port = +(flags.find((x) => +x) || 4600)
const W = fs.mkdtempSync('/tmp/leaf-live.'),
  sleep = (t) => new Promise((k) => setTimeout(k, t)),
  list = apps.split(','),
  folders = list.map((_, i) => W + (i && flags.includes('apart') ? '/elsewhere' : '/project'))
let text = '\\documentclass{article}\n\\begin{document}\n'
for (let i = 1; i < 10; i++) text += `Paragraph ${i}.\n\n`
text += '% begin A\n\nBetween the two.\n\n% begin B\n\n'
for (let i = 1; i < 10; i++) text += `Paragraph 1${i}.\n\n`
if (flags.includes('big'))
  for (let i = 1; i <= 10000; i++) text += `Line ${i} of a long text, as in a book.\n${i % 5 ? '%' : ''}\n`
text += '% notes\n% end\n\\end{document}\n'
for (const P of new Set(folders)) {
  fs.mkdirSync(P + '/.leaf/base', { recursive: true })
  fs.writeFileSync(P + '/main.tex', text)
  // The text as last synced, so that a copy that connects after another has typed can merge.
  fs.writeFileSync(P + '/.leaf/base/main.tex', text)
  const sha = crypto.createHash('sha256').update(text).digest('hex')
  fs.writeFileSync(P + '/.leaf/base.json', JSON.stringify({ 'main.tex': sha }))
  fs.writeFileSync(
    P + '/.leaf/config.json',
    JSON.stringify({ kind: 'overleaf', overleafProjectId: 'p1', engine: 'pdflatex', mainFile: 'main.tex' }),
  )
}
// Overleaf's own code, fetched once: it isn't Leaf's to hand on.
const need = os.homedir() + '/Library/Caches/leaf-livetest',
  overleaf = 'https://raw.githubusercontent.com/overleaf/overleaf/main/',
  types = overleaf + 'services/document-updater/app/js/sharejs/types/'
if (!fs.existsSync(need + '/ranges.cjs')) {
  fs.mkdirSync(need, { recursive: true })
  X(
    'npm',
    [
      'install',
      '--ignore-scripts',
      '--prefix',
      need,
      'https://codeload.github.com/overleaf/socket.io/tar.gz/refs/tags/0.9.19-overleaf-12',
    ],
    { stdio: 'inherit' },
  )
  for (const [f, from] of [
    ['text.js', types + 'text.js'],
    ['helpers.js', types + 'helpers.js'],
    ['ranges.cjs', overleaf + 'libraries/ranges-tracker/index.cjs'],
  ])
    X('curl', ['-fsS', '-o', `${need}/${f}`, from], { stdio: 'inherit' })
}
const srv = spawn('node', [__dirname + '/server.js'], {
  env: { ...process.env, PORT: port, NODE_PATH: need + '/node_modules', OVERLEAF_TEXT: need + '/text.js', OVERLEAF_RANGES: need + '/ranges.cjs' },
  stdio: ['ignore', 'inherit', 'inherit'],
})
const ctl = async (o) => (await fetch(`http://127.0.0.1:${port}/ctl`, { method: 'POST', body: JSON.stringify(o) })).json()
const signins = []
const run = (app, name, folder) => {
  const id = X('/usr/libexec/PlistBuddy', ['-c', 'Print :CFBundleIdentifier', app + '/Contents/Info.plist'])
    .toString()
    .trim()
  if (['local.leaf.editor', 'local.leaf.experimental'].includes(id)) throw 'not a test copy: ' + id
  const d = path.join(os.homedir(), 'Library/Application Support', `Leaf (${id})`)
  fs.mkdirSync(d, { recursive: true })
  const c = d + '/overleaf-session'
  if (fs.existsSync(c)) throw 'already signed in: ' + c
  fs.writeFileSync(c, 'fake' + name)
  signins.push(c)
  const p = spawn(
    app + '/Contents/MacOS/Leaf',
    [
      '-LeafOpenProject',
      folder,
      '-LeafShare',
      name,
      '-LeafShareSeconds',
      secs,
      '-LeafBench',
      `${W}/${name}.json`,
      '-editorLayout',
      'editor',
      '-LeafOverleafHost',
      `http://127.0.0.1:${port}`,
      ...(undo ? ['-LeafShareUndo', 'YES'] : []),
    ],
    { stdio: 'ignore' },
  )
  p.done = new Promise((k) => p.on('exit', k))
  return p
}
;(async () => {
  let bad = 0
  const fail = (m) => {
    console.log('FAIL', m)
    bad++
  }
  await sleep(1000)
  await ctl({ reset: { 'main.tex': text } })
  const procs = list.map((a, i) => run(a, 'AB'[i], folders[i])),
    want = [],
    t0 = Date.now()
  while ((await ctl({})).clients < 1) {
    if (Date.now() - t0 > 40000) {
      fail('Leaf never connected')
      break
    }
    await sleep(500)
  }
  await sleep(4000)
  // each writer writes words a letter at a time: in a comment of its own, and inside Leaf's own lines
  const writer = async (w) => {
    for (let n = 1; Date.now() - t0 < secs * 1000; n++) {
      const word = `w${w}x${n}z`
      // letter by letter at the end of some line; the server keeps the writer's caret in its place while others type
      let start = String.raw`^% (?:[AB]-\d+\.|notes).*$`
      for (const ch of ' ' + word) {
        await ctl({ type: { w, ch, start } })
        start = undefined
        await sleep(30 + Math.random() * 120)
      }
      want.push(word)
      await sleep(Math.random() * 1200)
    }
  }
  if (flags.includes('refuse')) setTimeout(() => ctl({ refuse: 3 }), secs * 400)
  const kicks = kick ? setInterval(() => ctl({ kick: 1 }).catch(() => {}), 9000) : 0
  if (away) {
    const third = (secs * 1000) / 3
    setTimeout(() => ctl({ away: 'fakeB' }), third)
    setTimeout(() => ctl({ away: '' }), 2 * third)
  }
  await Promise.all([...Array(+N)].map((_, i) => writer(i + 1)))
  await sleep(t0 + secs * 1000 - Date.now())             // with no coauthor there was nothing to wait for
  clearInterval(kicks)
  const until = Date.now() + 90000
  let R = {}
  while (Date.now() < until && Object.keys(R).length < list.length) {
    await sleep(1000)
    list.forEach((_, i) => {
      const n = 'AB'[i]
      if (!R[n] && fs.existsSync(`${W}/${n}.json`))
        try {
          R[n] = JSON.parse(fs.readFileSync(`${W}/${n}.json`))
        } catch {}
    })
  }
  const end = await ctl({}),
    there = end.docs['main.tex']
  for (const [n, r] of Object.entries(R)) {
    const { text: t, undone, ...rest } = r
    console.log(n, JSON.stringify(rest).slice(0, 600))
    if (r.error) fail(n + ' ' + r.error)
    if (!undo && t !== there) fail(`editor ${n} differs from Overleaf`)
    // Leaf's lines may have a coauthor's words inside: take those out first
    let bare = t
    for (const w of want) bare = bare.replace(' ' + w, '').replace(w, '')
    let lost = []
    for (let i = 1; i <= (r.typed || 0); i++) if (bare.split(`% ${n}-${i}.`).length !== 2) lost.push(i)
    console.log(`${n}: ${r.typed - lost.length} of ${r.typed} lines whole`, lost.length ? 'CHECK ' + lost.slice(0, 8) : '')
    if (!r.typed) fail(n + ' typed nothing')
    const miss = want.filter((w) => t.split(w).length !== 2)
    if (miss.length) fail(`${n}: coauthors' words lost, split or twice: ${miss.slice(0, 8)}`)
    if (undo) {
      if (undone !== there) fail('after Undo, editor differs from Overleaf')
      let u = undone
      const gone = want.filter((w) => u.split(w).length !== 2)
      if (gone.length) fail(`Undo changed coauthors' words: ${gone.slice(0, 8)}`)
      if (/% [AB]-|-\d+\./.test(u.replace(/w\dx\d+z/g, ''))) fail('Undo left own typing: ' + (u.match(/.*% [AB]-.*/) || [])[0])
    }
  }
  if (Object.keys(R).length < list.length) fail('no results from a copy')
  for (const P of new Set(folders)) {
    if (fs.readFileSync(P + '/main.tex', 'utf8') !== there) fail('file differs from Overleaf in ' + P)
    if (fs.existsSync(P + '/.leaf/conflicts.json')) fail('asked about a conflict in ' + P)
  }
  // Each copy sends the PDFs it typeset, and not its last one again because the other's is there now.
  console.log('PDFs sent:', end.uploads.map(([t, name, who]) => `${who} ${name} at ${Math.round((t - t0) / 1000)} s`).join(', '))
  const L = end.late.sort((a, b) => a - b),
    q = (p) => L[Math.floor(p * (L.length - 1))]
  console.log(
    `coauthors' words ${want.length}; edits ${end.ops}, repeats caught ${end.dups}, connections ${end.conns}, errors ${JSON.stringify(end.errors.slice(0, 5))}`,
  )
  console.log(`round trip coauthor -> Leaf -> server ms: median ${q(0.5)}, 95% ${q(0.95)}, max ${q(1)}`)
  if (end.errors.length) fail('server errors')
  for (const p of procs)
    if (p.exitCode === null) {
      await Promise.race([p.done, sleep(4000)])
      p.kill()
    }
  signins.forEach((c) => fs.unlinkSync(c))
  srv.kill()
  for (const P of new Set(folders)) console.log(fs.readFileSync(P + '/.leaf/sync.log', 'utf8').split('\n').slice(-15).join('\n'))
  console.log(bad ? `FAILED (${bad}), kept ${W}` : 'passed ' + W)
  process.exit(bad ? 1 : 0)
})().catch((e) => {
  console.log('FAILED', e)
  signins.forEach((c) => {
    try {
      fs.unlinkSync(c)
    } catch {}
  })
  srv.kill()
  process.exit(1)
})
