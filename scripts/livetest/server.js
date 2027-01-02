// A stand-in for Overleaf's real-time server, for run.js: it combines edits with Overleaf's own code, keeps the
// changes made, checks hashes, recognises repeats, and can lose connections and confirmations (DROP), answer late
// (LAG, ms), remember few changes (KEEP), let no WebSocket through (POLL) and refuse. POST /ctl {reset, kick, refuse, away, edit, type, event} steers
// it, and `edit` by a coauthor may be tracked; the project has Track Changes unless FREE. `away` keeps out whoever is signed in with that cookie, as if off the network, until it is ''.
const http = require('http'),
  crypto = require('crypto')
const ST = require(process.env.OVERLEAF_TEXT),
  Ranges = require(process.env.OVERLEAF_RANGES)
const PORT = +process.env.PORT || 4567,
  J = () => Math.random() * (+process.env.LAG || 60),
  KEEP = +process.env.KEEP || 100
const sio = require('socket.io')
let carets = {},
  docs = {},
  files = [],
  late = [],
  seen = {},
  drops = 0,
  stats = { ops: 0, dups: 0, errors: [], conns: 0 },
  refuse = 0,
  away = '',
  uploads = [],
  threads = {},
  tracking = {}
const users = {
  me: { _id: 'me', id: 'me', first_name: 'Sam', last_name: 'Sample', email: 'sam@example.com' },
  ada: { _id: 'ada', id: 'ada', first_name: 'Ada', last_name: 'Example', email: 'ada@example.com' },
}
const mk = (id, name, text) =>
  (docs[id] = { id, name, text, v: 3, hist: [], ranges: new Ranges([], []), q: Promise.resolve() })
const enc = (l) => unescape(encodeURIComponent(l)),
  hash = (c) =>
    crypto
      .createHash('sha1')
      .update('blob ' + c.length + '\0')
      .update(c, 'utf8')
      .digest('hex')
function reset(o) {
  docs = {}
  threads = {}
  tracking = {}
  for (const [i, [n, t]] of Object.entries(o).entries()) mk('d' + i, n, t)
  stats = { ops: 0, dups: 0, errors: [], conns: 0 }
  for (const s of all()) s.disconnect()
}
const all = () => io.sockets.clients(),
  isAway = (headers) => away && (headers.cookie || '').includes(away)
function apply(d, u, source) {
  // as model.applyOp
  const at0 = d.v
  if (u.v > d.v) throw 'Op at future version'
  if (u.v + 80 < d.v) throw 'Op too old'
  let op = u.op.map((c) => (c.i != null ? { ...c, i: c.i.replace(/[\uD800-\uDFFF]/g, '\uFFFD') } : c)),
    v = u.v
  for (const h of d.hist.slice(d.hist.length - (d.v - v))) {
    if ((u.dupIfSource || []).includes(h.meta.source)) {
      stats.dups++
      send(d, { v, doc: d.id, op, meta: { source }, dup: true })
      return
    }
    op = ST.transform(op, h.op, 'left')
    v++
  }
  const next = ST.apply(d.text, op)
  if (u.hash && u.v === at0 && hash(next) !== u.hash) throw 'Invalid hash'
  for (const c of op)
    for (const w in carets) {
      const k = carets[w]
      if (c.i != null) {
        if (c.p < k) carets[w] += c.i.length
      } else if (c.d != null && c.p < k) carets[w] -= Math.min(c.d.length, k - c.p)
    }
  d.text = next
  d.v++
  seen[d.id + d.v] = Date.now()
  if (source != 'web' && seen[d.id + u.v] && u.v > (d.top || 0)) {
    late.push(Date.now() - seen[d.id + u.v])
    d.top = u.v
  }
  stats.ops++
  const rec = { doc: d.id, op, v, meta: { ...u.meta, source, user_id: source == 'web' ? 'ada' : 'me', ts: Date.now() } }
  d.ranges.track_changes = !!rec.meta.tc                                 // as RangesManager.applyUpdate
  if (rec.meta.tc) d.ranges.setIdSeed(rec.meta.tc)
  for (const c of op) d.ranges.applyOp({ ...c }, { user_id: rec.meta.user_id })
  d.ranges.validate(d.text)
  d.hist.push(rec)
  send(d, rec)
}
function send(d, u) {
  const drop = Math.random() < (+process.env.DROP || 0)
  for (const s of all()) {
    if (s.pid === u.meta.source) {
      if (drop) {
        s.disconnect()
        continue
      }
      later(s, () => s.emit('otUpdateApplied', { v: u.v, doc: d.id }))
    } else if (!u.dup) later(s, () => s.emit('otUpdateApplied', JSON.parse(JSON.stringify(u))))
  }
}
const rangesOf = (d, text) => ({
  changes: d.ranges.changes.map((c) => ({ ...c, op: { ...c.op, [c.op.i != null ? 'i' : 'd']: text(c.op.i ?? c.op.d) } })),
  comments: d.ranges.comments.map((c) => ({ ...c, op: { ...c.op, c: text(c.op.c) } })),
})
const tell = (...event) => {
  for (const s of all()) later(s, () => s.emit(...event))
}
// What a project's address takes beside its texts: comments, and accepting changes. Answers with undefined if that isn't it.
function review(method, path, body, user = 'me') {
  const [what, id, sub, a, b, c] = path,
    say = (t, content) => {
      const m = { id: 'm' + crypto.randomBytes(6).toString('hex'), content, timestamp: Date.now(), user_id: user, user: users[user] }
      threads[t] ??= { messages: [] }
      threads[t].messages.push(m)
      tell('new-comment', t, m)
    }
  if (what == 'threads') return threads
  if (what == 'ranges') return Object.values(docs).map((d) => ({ id: d.id, ranges: rangesOf(d, (t) => t) }))
  if (what == 'changes') return Object.values(users)
  if (what == 'track_changes') {
    tracking = body.on_for
    tell('toggle-track-changes', tracking)
  } else if (what == 'thread' && method == 'DELETE') {
    threads[id].messages = threads[id].messages.filter((m) => m.id != a)
    tell('delete-message', id, a)
  } else if (what == 'thread' && b == 'edit') {
    threads[id].messages.find((m) => m.id == a).content = body.content
    tell('edit-message', id, a, body.content)
  } else if (what == 'thread') say(id, body.content)
  else if (what == 'doc' && sub == 'changes') {
    const unknown = body.change_ids.filter((i) => !docs[id].ranges.getChange(i))
    if (unknown.length) stats.errors.push('accepted unknown ' + unknown)
    docs[id].ranges.removeChangeIds(body.change_ids)
    tell('accept-changes', id, body.change_ids)
  } else if (what == 'doc' && method == 'DELETE') {
    docs[id].ranges.removeCommentId(a)
    delete threads[a]
    tell('delete-thread', a)
  } else if (what == 'doc' && b == 'resolve') {
    Object.assign(threads[a], { resolved: true, resolved_by_user_id: user, resolved_at: new Date().toISOString() })
    tell('resolve-thread', a, users[user])
  } else if (what == 'doc' && b == 'reopen') {
    for (const k of ['resolved', 'resolved_by_user_id', 'resolved_at']) delete threads[a][k]
    tell('reopen-thread', a)
  } else return undefined
  return {}
}
function later(s, f) {
  s.fq = (s.fq || Promise.resolve()).then(
    () =>
      new Promise((k) =>
        setTimeout(() => {
          f()
          k()
        }, J() / 6),
      ),
  )
} // in order
const srv = http.createServer((q, r) => {
  const u = q.url.split('?')[0]
  if (u.startsWith('/socket.io')) return
  let b = []
  q.on('data', (c) => b.push(c))
  q.on('end', () => {
    b = Buffer.concat(b)
    if (u == '/ctl') {
      const c = JSON.parse(b)
      if (c.reset) reset(c.reset)
      if (c.kick) for (const s of all()) s.disconnect()
      if (c.refuse != null) refuse = c.refuse
      if (c.away != null) {
        away = c.away
        for (const s of all()) if (isAway(s.handshake.headers)) s.disconnect()
      }
      if (c.edit) {
        const d = docs[c.edit.doc]
        try {
          apply(d, { v: d.v, op: c.edit.op, meta: c.edit.meta }, c.edit.source || 'web')
        } catch (e) {
          stats.errors.push('web ' + e)
        }
      }
      if (c.type) {
        const { w, ch, start } = c.type,
          d = docs.d0
        if (start) {
          const lines = [...d.text.matchAll(new RegExp(start, 'gm'))],
            line = lines[Math.floor(Math.random() * lines.length)]
          carets[w] = line.index + line[0].length
        }
        const p = carets[w]
        apply(d, { v: d.v, op: [{ i: ch, p }] }, 'web')
        carets[w] = p + ch.length
        const before = d.text.slice(0, carets[w]).split('\n')
        const at = { row: before.length - 1, column: before.at(-1).length }
        for (const s of all())
          s.emit('clientTracking.clientUpdated', {
            id: 'P.w' + w,
            name: 'Ada Example ' + w,
            user_id: 'u' + w,
            doc_id: d.id,
            ...at,
          })
      }
      if (c.review) review(c.review.method || 'POST', c.review.path, c.review.body || {}, 'ada')
      if (c.event) for (const s of all()) s.emit(...c.event)
      return r.end(
        JSON.stringify({
          docs: Object.fromEntries(Object.values(docs).map((d) => [d.name, d.text])),
          v: Object.values(docs).map((d) => d.v),
          ranges: Object.fromEntries(Object.values(docs).map((d) => [d.name, rangesOf(d, (t) => t)])),
          threads,
          tracking,
          ...stats,
          clients: all().length,
          files: files.map((f) => f.name),
          uploads,
          late,
        }),
      )
    }
    if (u.endsWith('/upload')) {
      const t = b.toString('latin1'),
        m = /name="qqfile"; filename="([^"]*)"[^]*?\r\n\r\n/.exec(t),
        end = t.lastIndexOf('\r\n--')
      const data = b.subarray(m.index + m[0].length, end),
        name = m[1]
      const old = [...Object.values(docs).map((d) => d.id), ...files.map((f) => f._id)].find((id) => (docs[id] || files.find((f) => f._id == id)).name == name)
      const answer = (id) => {
        uploads.push([Date.now(), name, /overleaf_session2=([^;]*)/.exec(q.headers.cookie || '')?.[1]])
        r.setHeader('content-type', 'application/json')
        r.end(JSON.stringify({ success: true, entity_id: id }))
      }
      if (old) {
        delete docs[old]
        files = files.filter((f) => f._id != old)
        for (const s of all()) s.emit('removeEntity', old, 'upload')
      }
      // A text is a document, unless it has a character that Overleaf's editor can't hold.
      if (/\.(tex|ltx|sty|cls|bib|txt)$/.test(name) && !/[\uD800-\uDFFF]/.test(data.toString())) {
        const d = mk('d' + Date.now(), name, data.toString())
        for (const s of all()) s.emit('reciveNewDoc', 'root', { _id: d.id, name }, 'upload', 'u')
        return answer(d.id)
      }
      const f = {
        _id: 'f' + Date.now(),
        name,
        hash: crypto
          .createHash('sha1')
          .update('blob ' + data.length + '\0')
          .update(data)
          .digest('hex'),
      }
      Object.defineProperty(f, 'data', { value: data })
      files.push(f)
      for (const s of all()) s.emit('reciveNewFile', 'root', f, 'upload', null, 'u')
      return answer(f._id)
    }
    if (q.method == 'GET' && u.includes('/file/')) {
      const f = files.find((f) => u.endsWith('/file/' + f._id))
      if (!f) r.writeHead(404)
      return r.end(f && f.data)
    }
    const [, project, , ...path] = u.split('/')
    if (project == 'project' && path.length) {
      const answer = review(q.method, path, b.length && /json/.test(q.headers['content-type']) ? JSON.parse(b) : {})
      if (answer) {
        r.setHeader('content-type', 'application/json')
        return r.end(JSON.stringify(answer))
      }
    }
    if (u == '/project' || u.startsWith('/project/')) return r.end('<meta name="ol-csrfToken" content="t">')
    r.writeHead(404)
    r.end()
  })
})
const io = sio.listen(srv, { 'log level': 0, transports: process.env.POLL ? ['xhr-polling'] : ['websocket', 'xhr-polling'] }),
  answer = srv.emit
srv.emit = function (event, q, ...rest) {
  if (event == 'request' && isAway(q.headers)) return q.socket.destroy()
  return answer.call(this, event, q, ...rest)
}
io.sockets.on('connection', (s) => {
  stats.conns++
  s.pid = 'P.' + Math.random().toString(36).slice(2)
  const joined = new Set()
  setTimeout(
    () =>
      s.emit('joinProjectResponse', {
        publicId: s.pid,
        permissionsLevel: 'owner',
        project: {
          features: { trackChanges: !process.env.FREE },
          trackChangesState: process.env.FREE ? undefined : tracking,
          owner: users.me,
          members: [users.ada],
          rootFolder: [
            {
              _id: 'root',
              name: 'rootFolder',
              docs: Object.values(docs).map((d) => ({ _id: d.id, name: d.name })),
              fileRefs: files,
              folders: [],
            },
          ],
        },
      }),
    J(),
  )
  s.on('joinDoc', (id, from, o, cb) => {
    if (typeof from == 'object') {
      cb = o
      from = -1
    }
    setTimeout(() => {
      const d = docs[id]
      if (!d) return cb({ message: 'no doc' })
      if (from >= 0 && d.v - from > KEEP) return cb({ message: 'doc updater could not load requested ops' })
      joined.add(id)
      const ans = [
        null,
        d.text.split('\n').map(enc),
        d.v,
        from < 0 ? [] : d.hist.slice(d.hist.length - (d.v - from)),
        rangesOf(d, enc),
        'sharejs-text-ot',
      ]
      later(s, () => cb(...ans))
    }, J())
  })
  s.on('leaveDoc', (id, cb) => later(s, cb))
  s.on('clientTracking.getConnectedUsers', (cb) => cb(null, [{ client_id: s.pid, user_id: 'me' }]))
  s.on('clientTracking.updatePosition', (c, cb) => {
    for (const o of all())
      if (o !== s) o.emit('clientTracking.clientUpdated', { ...c, id: s.pid, name: 'Ada Example', user_id: 'u1' })
    if (cb) cb()
  })
  s.on('applyOtUpdate', (id, u, cb) => {
    if (!joined.has(id)) stats.errors.push('not joined')
    const d = docs[id]
    const lose = Math.random() < (+process.env.DROP || 0) / 2
    if (lose) {
      s.disconnect()
      if (Math.random() < 0.5) return
    } // lost before or after it arrived
    setTimeout(() => {
      if (!lose) later(s, () => cb())
      d.q = d.q.then(
        () =>
          new Promise((k) =>
            setTimeout(() => {
              try {
                if (refuse > 0) {
                  refuse--
                  throw 'refused on purpose'
                }
                apply(d, u, s.pid)
              } catch (e) {
                if (e != 'refused on purpose') stats.errors.push(String(e))
                for (const c of all()) {
                  c.emit('otUpdateError', String(e), { doc_id: id })
                  c.disconnect()
                }
              }
              k()
            }, J() / 2),
          ),
      )
    }, J() / 2)
  })
})
reset({ 'main.tex': 'start\n' })
srv.on('connection', (c) => c.on('error', () => {})) // socket.io listens for a lost one's errors only until it closes it
srv.listen(PORT, '127.0.0.1', () => console.log('up'))
