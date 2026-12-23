/**
 * A device that is linked already, for testing how the app gets linked:
 * written from docs/PLAY-ON-DEVICE.md in the Kultr repository and nothing
 * else. It puts its link into the pretend Navidrome account, answers the
 * app's question, and lets it in. On the way it also does what someone in
 * between could try: another answer, and a group of their own.
 *
 *     node host.mjs http://127.0.0.1:4535 [ios] [wss://messenger]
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
const pause = (ms) => new Promise((resolve) => setTimeout(resolve, ms))
const say = (text) => console.log(`${new Date().toISOString().slice(11, 23)} ${text}`)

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

const secret = randomBytes(32)
const link = randomBytes(32)
const room = b64(derive(secret, 'kultr/room/1'))
const linkKey = derive(link, 'kultr/link/1')
const groupKey = derive(secret, 'kultr/messages/1')

const rest = async (method, more) => (await (await fetch(`${navidrome}/rest/${method}?${new URLSearchParams({ u: 'demo', f: 'json', ...more })}`)).json())['subsonic-response']
const { playlist } = await rest('createPlaylist', { name: 'Kultr devices' })
await rest('updatePlaylist', { playlistId: playlist.id, comment: `kultr-link:1:${room}:${b64(link)}` })

const session = b64(randomBytes(9))
const keys = createECDH('prime256v1')
const me = { id: b64(randomBytes(12)), name: 'Desk', os: 'desktop', pub: b64(keys.generateKeys()) }
let count = 0

const socket = new WebSocket(`${messenger}/v1/room/${room}`)
const toDoor = (message, to) =>
  socket.send(JSON.stringify({ to, m: `l${encrypt(linkKey, JSON.stringify({ s: b64(randomBytes(9)), n: 1, ...message }), `l:${room}`)}` }))
const toGroup = (message) => socket.send(JSON.stringify({ m: `g${encrypt(groupKey, JSON.stringify({ ...message, s: session, n: ++count }), `g:${room}`)}` }))

/** A box only the device that asked can open. */
function boxFor(asker, given) {
  const mine = createECDH('prime256v1')
  const pub = mine.generateKeys()
  const key = derive(mine.computeSecret(raw(asker.pub)), 'kultr/allow/1', Buffer.concat([raw(asker.pub), pub]))
  return { pub: b64(pub), box: encrypt(key, JSON.stringify(given), `allow:${asker.id}`) }
}

const answers = new Map()
let allowed = false
let done

socket.onmessage = async (event) => {
  if (event.data === 'pong') return
  const { from, m } = JSON.parse(event.data)
  if (!m) return
  if (m[0] === 'g') {
    const message = JSON.parse(decrypt(groupKey, m.slice(1), `g:${room}`))
    if (message.k !== 'hello') return
    assert.ok(allowed, 'nobody gets in before they are allowed')
    assert.equal(message.os, os)
    toGroup({ k: 'hello', v: 1, ...me, lib: 'n' })
    done(`the app is linked and says hello as “${message.name}”`)
    return
  }
  const ask = JSON.parse(decrypt(linkKey, m.slice(1), `l:${room}`))
  if (ask.k !== 'ask') return
  assert.match(ask.q, /^[A-Za-z0-9_-]{43}$/)
  if (!ask.pub) {
    assert.equal(ask.r, undefined, 'the first question gives nothing away')
    const t = Math.floor(Date.now() / 600_000)
    const time = Buffer.alloc(8)
    time.writeBigInt64BE(BigInt(t))
    const a = b64(derive(secret, 'kultr/check/2', Buffer.concat([raw(ask.q), time])))
    answers.set(ask.q, { t, a })
    say('the app asks')
    toDoor({ k: 'check', to: ask.id, q: ask.q, t, a }, from)
    // Someone in between with an answer of their own: the first one counts.
    toDoor({ k: 'check', to: ask.id, q: ask.q, t, a: b64(randomBytes(32)) }, from)
    return
  }
  const answer = answers.get(ask.q)
  assert.ok(answer, 'the key only comes after the answer')
  assert.equal(b64(sha256(raw(ask.pub), raw(ask.r))), ask.q, 'the key is the one it settled on')
  assert.equal(ask.t, answer.t)
  if (allowed) return
  allowed = true
  const number = String(sha256(Buffer.from('kultr/check/2'), raw(ask.q), raw(ask.r), raw(answer.a)).readUInt32BE(0) % 1_000_000).padStart(6, '0')
  say(`the number is ${number.slice(0, 3)} ${number.slice(3)}`)
  // A group of someone else's, for the account's room and with a number that can't be right.
  toDoor({ k: 'allow', to: ask.id, q: ask.q, ...boxFor(ask, { s: b64(randomBytes(32)), p: b64(link) }) })
  await pause(12_000)
  toDoor({ k: 'allow', to: ask.id, q: ask.q, ...boxFor(ask, { s: b64(secret), p: b64(link) }) })
  say('allowed')
}

const end = new Promise((resolve) => (done = resolve))
const late = setTimeout(() => {
  say('the app never got in')
  process.exit(1)
}, 420_000)
say(await end)
clearTimeout(late)
// Long enough for the app to see this device.
await pause(30_000)
process.exit(0)
