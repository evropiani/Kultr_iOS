/**
 * Another device for testing Konnekt, written from docs/KONNEKT.md in the
 * Kultr repository and nothing else: finds the app in the simulator through
 * the pretend Navidrome, asks to be let in, controls it, and is then
 * controlled by it.
 *
 *     node peer.mjs http://127.0.0.1:4533 [ios] [wss://messenger]
 */
import assert from 'node:assert/strict'
import { createCipheriv, createDecipheriv, createECDH, createHash, hkdfSync, randomBytes } from 'node:crypto'

const navidrome = process.argv[2]
const os = process.argv[3] ?? 'ios'
const messenger = process.argv[4] ?? 'wss://kultr-messenger.evropiani.workers.dev'

const b64 = (bytes) => Buffer.from(bytes).toString('base64url')
const raw = (text) => Buffer.from(text, 'base64url')
const derive = (secret, info, salt = Buffer.alloc(0)) => Buffer.from(hkdfSync('sha256', secret, salt, info, 32))
const sha256 = (...parts) => createHash('sha256').update(Buffer.concat(parts)).digest()

function encrypt(key, text, context) {
  const nonce = randomBytes(12)
  const cipher = createCipheriv('aes-256-gcm', key, nonce).setAAD(Buffer.from(context))
  return b64(Buffer.concat([nonce, cipher.update(text), cipher.final(), cipher.getAuthTag()]))
}
function decrypt(key, sealed, context) {
  const bytes = raw(sealed)
  const plain = createDecipheriv('aes-256-gcm', key, bytes.subarray(0, 12)).setAAD(Buffer.from(context)).setAuthTag(bytes.subarray(-16))
  return Buffer.concat([plain.update(bytes.subarray(12, -16)), plain.final()]).toString()
}

const clock = () => new Date().toISOString().slice(11, 23)
const pause = (ms) => new Promise((resolve) => setTimeout(resolve, ms))
async function until(what, check, seconds = 20) {
  const start = Date.now()
  for (;;) {
    const value = await check()
    if (value) {
      console.log(`${clock()} ok    ${what} (${Date.now() - start} ms)`)
      return value
    }
    if (Date.now() - start > seconds * 1000) {
      console.log(`never happened: ${what}. The last things heard:\n${heard.slice(-25).map((message) => `      ${JSON.stringify(message)}`).join('\n')}`)
      assert.fail(`never happened: ${what}`)
    }
    await pause(50)
  }
}

// ------------------------------------------------------------- being let in --

const link = await until('the app made its link in the account', async () => {
  const answer = await fetch(`${navidrome}/rest/getPlaylists?u=demo&f=json`).then((response) => response.json()).catch(() => null)
  const playlist = answer?.['subsonic-response'].playlists.playlist.find((entry) => entry.comment?.startsWith('kultr-link:1:'))
  return playlist?.comment.split(':')
}, 240)
const [room, linkKey] = [link[2], derive(raw(link[3]), 'kultr/link/1')]

const id = b64(randomBytes(12))
const session = b64(randomBytes(9))
let count = 0
const curve = createECDH('prime256v1')
const pub = b64(curve.generateKeys())
// Ties this device to its key before the app answers, without showing the key.
const r = randomBytes(16)
const q = b64(sha256(raw(pub), r))
let check = null
let number = null
let groupKey = null
let app = null
let appConnection = null
const heard = []

const socket = new WebSocket(`${messenger}/v1/room/${room}`)
await new Promise((resolve, reject) => {
  socket.onopen = resolve
  socket.onerror = () => reject(new Error('the messenger did not answer'))
})
const post = (message) => socket.send(JSON.stringify({ m: message }))
const about = { id, name: 'Laptop', os: 'desktop', pub }
const ask = () => {
  const shown = check ? { pub, r: b64(r), t: check.t } : {}
  post(`l${encrypt(linkKey, JSON.stringify({ k: 'ask', s: session, n: ++count, id, name: about.name, os: about.os, q, ...shown }), `l:${room}`)}`)
}
/** What the group answers to a question at a time: only its devices can work it out. */
const answerOf = (secret, step) => {
  const time = Buffer.alloc(8)
  time.writeBigInt64BE(BigInt(step))
  return b64(derive(secret, 'kultr/check/2', Buffer.concat([raw(q), time])))
}
const say = (message) => post(`g${encrypt(groupKey, JSON.stringify({ ...message, s: session, n: ++count }), `g:${room}`)}`)
const hello = (back) => say({ k: 'hello', v: 1, ...about, lib: 'n', ...(back ? { ask: true } : {}) })

/** What this pretend device plays. */
const mine = { k: 'state', p: 'idle', i: -1, total: 0, pos: 0, dur: 0, vol: 80, shuffle: false, karousel: false, repeat: 'off', src: '', song: null }
let queue = []
const shareState = () => say(mine)
const shareQueue = () => say({ k: 'queue', from: 0, total: queue.length, i: mine.i, songs: queue })

socket.onmessage = (event) => {
  if (event.data === 'pong') return
  const { from, m, joined, left } = JSON.parse(event.data)
  // Someone new in the room may be able to let this device in.
  if (joined && !groupKey) ask()
  if (joined || left) heard.push({ k: joined ? 'joined' : 'left', at: clock(), who: joined ?? left })
  if (!m) return
  if (m[0] === 'l') {
    const message = JSON.parse(decrypt(linkKey, m.slice(1), `l:${room}`))
    if (message.k === 'check' && message.to === id && message.q === q && !check) {
      check = message
      assert.ok(Math.abs(check.t - Math.floor(Date.now() / 600_000)) <= 1, 'the answer is from now')
      number = String(sha256(Buffer.from('kultr/check/2'), raw(q), r, raw(check.a)).readUInt32BE(0) % 1_000_000).padStart(6, '0')
      ask()
    }
    if (message.k === 'allow' && message.to === id && message.q === q) {
      const shared = curve.computeSecret(raw(message.pub))
      const key = derive(shared, 'kultr/allow/1', Buffer.concat([raw(pub), raw(message.pub)]))
      const given = JSON.parse(decrypt(key, message.box, `allow:${id}`))
      assert.equal(b64(derive(raw(given.s), 'kultr/room/1')), room, 'the secret belongs to this room')
      assert.ok(check, 'a number was shown first')
      assert.equal(answerOf(raw(given.s), check.t), check.a, 'the number came from this group')
      groupKey = derive(raw(given.s), 'kultr/messages/1')
    }
    return
  }
  if (!groupKey) return
  const message = JSON.parse(decrypt(groupKey, m.slice(1), `g:${room}`))
  heard.push({ at: clock(), ...message })
  if (message.k === 'hello') {
    app = message
    appConnection = from
    if (message.ask) {
      hello(false)
      shareState()
    }
  }
  if (message.k === 'watch' && message.on) shareQueue()
  if (message.k === 'cmd' && message.to === session) obey(message)
}

function obey(order) {
  console.log(`      told to ${order.do}${order.pos === undefined ? '' : ` ${order.pos}`}${order.vol === undefined ? '' : ` ${order.vol}`}${order.i === undefined ? '' : ` #${order.i}`}`)
  if (order.do === 'load' || order.do === 'start') {
    queue = order.songs
    Object.assign(mine, { i: order.i, total: queue.length, pos: order.pos ?? 0, dur: 90_000, p: order.play === false ? 'paused' : 'playing' })
  }
  if (order.do === 'next') Object.assign(mine, { i: mine.i + 1, pos: 0 })
  if (order.do === 'jump') Object.assign(mine, { i: order.i, pos: 0, p: 'playing' })
  if (order.do === 'pause') mine.p = 'paused'
  if (order.do === 'play') mine.p = 'playing'
  if (order.do === 'seek') mine.pos = order.pos
  if (order.do === 'volume') mine.vol = order.vol
  if (order.do === 'remove') queue.splice(order.i, 1)
  mine.total = queue.length
  mine.song = queue[mine.i] ?? null
  say({ k: 'done', to: order.s, c: order.c, ok: true })
  shareState()
  if (['load', 'start', 'remove'].includes(order.do)) shareQueue()
}

ask()
await until('the app answered the question', () => number, 60)
console.log(`      the number is ${number.slice(0, 3)} ${number.slice(3)}`)
await until('the app let this device in', () => groupKey, 60)
hello(true)
// A busy Mac can keep the app from answering for a while after a sheet closed.
await until('the app said hello', () => app?.os === os && app, 90)

// ------------------------------------------------------------- controlling --

const state = () => heard.findLast((message) => message.k === 'state')
let orders = 0
async function order(what, seconds = 30) {
  const c = ++orders
  say({ k: 'cmd', to: app.s, c, ...what })
  const done = await until(`${what.do} was done`, () => heard.find((message) => message.k === 'done' && message.c === c && message.to === session), seconds)
  assert.equal(done.ok, true, JSON.stringify(done))
}
const song = (n) => ({ id: `s${n}`, t: 'x' })

await until('it says what it plays', state)
say({ k: 'watch', on: true })
await order({ do: 'load', songs: [1, 2, 3, 4, 5, 6].map(song), i: 1, pos: 20_000, play: true, src: 'Northern Glass', repeat: 'all' })
await until('the second song plays there', () => state().p === 'playing' && state().song?.t === 'Meridian' && state().i === 1 && state().total === 6)
assert.ok(state().pos >= 19_000 && state().pos < 32_000, `from the same place: ${state().pos}`)
assert.equal(state().repeat, 'all')
await until('its queue came', () => heard.findLast((message) => message.k === 'queue')?.songs.map((entry) => entry.t).join() === 'Aurora,Meridian,Fjord Lights,Slow Compass,Polar Day,Afterglow')
await order({ do: 'next' })
await until('the third song plays', () => state().p === 'playing' && state().song?.t === 'Fjord Lights')
await order({ do: 'seek', pos: 40_000 })
await until('from 0:40', () => state().pos >= 39_000 && state().pos < 50_000)
await order({ do: 'volume', vol: 40 })
await until('at 40 %', () => state().vol === 40)
await order({ do: 'pause' })
await until('it paused', () => state().p === 'paused')
await order({ do: 'remove', i: 5, id: 's6' })
await until('one song fewer', () => state().total === 5)
await order({ do: 'move', i: 4, id: 's5', dest: 3 })
await until('and two swapped', () => heard.findLast((message) => message.k === 'queue')?.songs.map((entry) => entry.id).join() === 's1,s2,s3,s5,s4')
await order({ do: 'play' })
await until('it plays again', () => state().p === 'playing')
await order({ do: 'volume', vol: 100 })
say({ k: 'watch', on: false })

// ---------------------------------------------------------- being controlled --

const told = (what) => heard.find((message) => message.k === 'cmd' && message.do === what)
const load = await until('the app moved its music here', () => told('load'), 150)
assert.deepEqual([load.i, load.songs.map((entry) => entry.id).join(), load.play, load.repeat], [2, 's1,s2,s3,s5,s4', true, 'all'])
assert.ok(load.pos >= 39_000, `from the same place: ${load.pos}`)
await until('and shows the queue of this device', () => heard.findLast((message) => message.k === 'watch')?.on === true)
// Drawing the big player for the first time takes a slow Mac a minute.
await until('its own music paused', () => state().p === 'paused', 120)
for (const what of ['pause', 'play', 'next', 'seek', 'volume', 'remove', 'start']) await until(`the app says ${what}`, () => told(what), 150)
assert.ok(told('seek').pos >= 30_000 && told('seek').pos < 32_000, `to 0:30: ${told('seek').pos}`)
assert.equal(told('volume').vol, 55)
assert.deepEqual([told('remove').i, told('remove').id], [4, 's4'])
assert.deepEqual([told('start').i, told('start').songs.map((entry) => entry.id).join()], [2, 's7,s8,s9,s10,s11,s12'])
await until('and takes its music back', () => heard.findLast((message) => message.k === 'watch')?.on === false, 240)
await until('playing there again', () => state().p === 'playing' && state().song?.id === 's9', 30)
await until('and paused here', () => mine.p === 'paused')
console.log('Konnekt works in both directions.')
process.exit(0)
