// Editing live with simulated coauthors must lose nothing, and Undo must take back only one's own.
//   node scripts/livetest/run.js <Leaf.app>[,<second.app>] <seconds> <coauthors> [kick] [refuse] [undo] [big] [port]
// Leaf types lines (`-LeafShare`, see Bench.swift) while the coauthors type words a letter at a time into the same
// lines; at the end editor, file and server must agree, with every line and word there once. `kick` cuts every
// connection now and then; `refuse` has the server refuse three edits in a row, which hands
// the file to sync for a while; `undo` ends with undoing all that Leaf typed; `big` adds 20,000 lines to the file.
// LAG, DROP and KEEP go to server.js.
// The apps need bundle ids of their own that aren't signed in, so that your Leaf's settings and sign-in are left alone.
const { spawn, execFileSync: X } = require('child_process'),
  fs = require('fs'),
  path = require('path'),
  os = require('os')
const [apps, secs, N, ...flags] = process.argv.slice(2),
  kick = flags.includes('kick'),
  undo = flags.includes('undo'),
  port = +(flags.find((x) => +x) || 4600)
const W = fs.mkdtempSync('/tmp/leaf-live.'),
  P = W + '/project',
  sleep = (t) => new Promise((k) => setTimeout(k, t)),
  list = apps.split(',')
fs.mkdirSync(P + '/.leaf', { recursive: true })
let text = '\\documentclass{article}\n\\begin{document}\n'
for (let i = 1; i < 10; i++) text += `Paragraph ${i}.\n\n`
text += '% begin A\n\nBetween the two.\n\n% begin B\n\n'
for (let i = 1; i < 10; i++) text += `Paragraph 1${i}.\n\n`
if (flags.includes('big'))
  for (let i = 1; i <= 10000; i++) text += `Line ${i} of a long text, as in a book.\n${i % 5 ? '%' : ''}\n`
text += '% notes\n% end\n\\end{document}\n'
fs.writeFileSync(P + '/main.tex', text)
fs.writeFileSync(
  P + '/.leaf/config.json',
  JSON.stringify({ kind: 'overleaf', overleafProjectId: 'p1', engine: 'pdflatex', mainFile: 'main.tex' }),
)
// Overleaf's own code, fetched once: it isn't Leaf's to hand on.
const need = os.homedir() + '/Library/Caches/leaf-livetest',
  types = 'https://raw.githubusercontent.com/overleaf/overleaf/main/services/document-updater/app/js/sharejs/types/'
if (!fs.existsSync(need + '/helpers.js')) {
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
  for (const f of ['text.js', 'helpers.js']) X('curl', ['-fsS', '-o', `${need}/${f}`, types + f], { stdio: 'inherit' })
}
const srv = spawn('node', [__dirname + '/server.js'], {
  env: { ...process.env, PORT: port, NODE_PATH: need + '/node_modules', OVERLEAF_TEXT: need + '/text.js' },
  stdio: ['ignore', 'inherit', 'inherit'],
})
const ctl = async (o) => (await fetch(`http://127.0.0.1:${port}/ctl`, { method: 'POST', body: JSON.stringify(o) })).json()
const signins = []
const run = (app, name) => {
  const id = X('/usr/libexec/PlistBuddy', ['-c', 'Print :CFBundleIdentifier', app + '/Contents/Info.plist'])
    .toString()
    .trim()
  if (['local.leaf.editor', 'local.leaf.experimental'].includes(id)) throw 'not a test copy: ' + id
  const d = path.join(os.homedir(), 'Library/Application Support', `Leaf (${id})`)
  fs.mkdirSync(d, { recursive: true })
  const c = d + '/overleaf-session'
  if (fs.existsSync(c)) throw 'already signed in: ' + c
  fs.writeFileSync(c, 'fake')
  signins.push(c)
  const p = spawn(
    app + '/Contents/MacOS/Leaf',
    [
      '-LeafOpenProject',
      P,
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
  const procs = list.map((a, i) => run(a, 'AB'[i])),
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
      let s = (await ctl({})).docs['main.tex'],
        at
      const lines = [...s.matchAll(/^% (?:[AB]-\d+\.|notes).*$/gm)],
        m = lines[Math.floor(Math.random() * lines.length)]
      at = m.index + m[0].length
      // letter by letter; the server keeps the writer's caret in its place while others type
      let first = at
      for (const ch of ' ' + word) {
        await ctl({ type: { w, ch, at: first } })
        first = undefined
        await sleep(30 + Math.random() * 120)
      }
      want.push(word)
      await ctl({
        event: [
          'clientTracking.clientUpdated',
          { id: 'P.w' + w, name: 'Ada Example ' + w, user_id: 'u' + w, doc_id: 'd0', row: 3 + w, column: 2 },
        ],
      })
      await sleep(Math.random() * 1200)
    }
  }
  if (flags.includes('refuse')) setTimeout(() => ctl({ refuse: 3 }), secs * 400)
  const kicks = kick ? setInterval(() => ctl({ kick: 1 }).catch(() => {}), 9000) : 0
  await Promise.all([...Array(+N)].map((_, i) => writer(i + 1)))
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
    there = end.docs['main.tex'],
    disk = fs.readFileSync(P + '/main.tex', 'utf8')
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
  if (disk !== there) fail('file differs from Overleaf')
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
  console.log(
    fs
      .readFileSync(P + '/.leaf/sync.log', 'utf8')
      .split('\n')
      .slice(-15)
      .join('\n'),
  )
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
