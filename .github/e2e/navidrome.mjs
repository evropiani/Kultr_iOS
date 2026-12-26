/**
 * A pretend Navidrome for testing Konnekt: two albums of beeps with covers,
 * playlists that remember their comments, and share links like Navidrome's.
 *
 *     node navidrome.mjs [port]
 */
import http from 'node:http'
import { crc32, deflateSync } from 'node:zlib'

const port = Number(process.argv[2] ?? 4533)
const SECONDS = 90
const RATE = 8000
const created = '2026-01-01T00:00:00Z'

const albums = [1, 2].map((a) => ({
  id: `al${a}`,
  name: ['Northern Glass', 'Night Bus Home'][a - 1],
  title: ['Northern Glass', 'Night Bus Home'][a - 1],
  artist: ['Lumen Atlas', 'Mira Vale'][a - 1],
  artistId: `ar${a}`,
  songCount: 6,
  duration: 6 * SECONDS,
  created,
  coverArt: `al${a}`,
}))
const titles = ['Aurora', 'Meridian', 'Fjord Lights', 'Slow Compass', 'Polar Day', 'Afterglow', 'Last Stop', 'Neon Rain', 'Window Seat', 'Terminal', 'Quiet Streets', 'Home by Four']
const songs = titles.map((title, i) => {
  const album = albums[Math.floor(i / 6)]
  return {
    id: `s${i + 1}`, parent: album.id, title, album: album.name, albumId: album.id, artist: album.artist, artistId: album.artistId,
    track: (i % 6) + 1, duration: SECONDS, suffix: 'wav', contentType: 'audio/wav', bitRate: 128, size: 44 + SECONDS * RATE * 2,
    created, coverArt: album.id, type: 'music', isDir: false,
  }
})
const playlists = new Map()
const shares = new Map()

/** An album's cover: 300 x 300 in one colour, as a PNG. */
function cover(number) {
  const side = 300
  const row = Buffer.concat([Buffer.from([0]), Buffer.alloc(side * 3, Buffer.from(number === 1 ? [30, 110, 140] : [190, 90, 40]))])
  const chunk = (name, data) => {
    const out = Buffer.alloc(12 + data.length)
    out.writeUInt32BE(data.length, 0)
    out.write(name, 4)
    data.copy(out, 8)
    out.writeUInt32BE(crc32(out.subarray(4, 8 + data.length)), 8 + data.length)
    return out
  }
  const head = Buffer.alloc(13)
  head.writeUInt32BE(side, 0)
  head.writeUInt32BE(side, 4)
  head.set([8, 2, 0, 0, 0], 8)
  return Buffer.concat([
    Buffer.from([137, 80, 78, 71, 13, 10, 26, 10]),
    chunk('IHDR', head),
    chunk('IDAT', deflateSync(Buffer.concat(Array(side).fill(row)))),
    chunk('IEND', Buffer.alloc(0)),
  ])
}

function beep(number) {
  const samples = SECONDS * RATE
  const wav = Buffer.alloc(44 + samples * 2)
  wav.write('RIFF', 0)
  wav.writeUInt32LE(36 + samples * 2, 4)
  wav.write('WAVEfmt ', 8)
  wav.writeUInt32LE(16, 16)
  wav.writeUInt16LE(1, 20)
  wav.writeUInt16LE(1, 22)
  wav.writeUInt32LE(RATE, 24)
  wav.writeUInt32LE(RATE * 2, 28)
  wav.writeUInt16LE(2, 32)
  wav.writeUInt16LE(16, 34)
  wav.write('data', 36)
  wav.writeUInt32LE(samples * 2, 40)
  for (let i = 0; i < samples; i++) wav.writeInt16LE(Math.round(6000 * Math.sin((2 * Math.PI * (200 + number * 20) * i) / RATE)), 44 + i * 2)
  return wav
}

function send(request, response, id) {
  const wav = beep(Number(id.slice(1)))
  response.setHeader('content-type', 'audio/wav')
  response.setHeader('accept-ranges', 'bytes')
  const range = /bytes=(\d+)-(\d*)/.exec(request.headers.range ?? '')
  if (!range) return response.end(wav)
  const from = Number(range[1])
  const to = range[2] ? Math.min(Number(range[2]), wav.length - 1) : wav.length - 1
  response.statusCode = 206
  response.setHeader('content-range', `bytes ${from}-${to}/${wav.length}`)
  return response.end(wav.subarray(from, to + 1))
}

const token = (id) => `${Buffer.from('{"alg":"HS256"}').toString('base64url')}.${Buffer.from(JSON.stringify({ id })).toString('base64url')}.c2lnbmVk`

/** /share/<id>/m3u lists the songs' own addresses, and /share/s/<token> plays one: no sign-in for either. */
function shared(request, response, path) {
  const [, , first, second] = path.split('/')
  if (first === 's') {
    const { id } = JSON.parse(Buffer.from(second.split('.')[1], 'base64url'))
    const open = [...shares.values()].some((share) => share.ids.includes(id))
    console.log(`a shared song: ${id} ${open ? '' : '(no such link any more)'}`)
    if (open) return send(request, response, id)
  }
  const share = shares.get(first)
  if (second === 'm3u' && share) return response.end(['#EXTM3U', ...share.ids.map((id) => `http://${request.headers.host}/share/s/${token(id)}`)].join('\n'))
  response.statusCode = 404
  response.end()
}

const server = http.createServer((request, response) => {
  response.setHeader('access-control-allow-origin', '*')
  response.setHeader('access-control-allow-headers', '*')
  response.setHeader('access-control-expose-headers', '*')
  if (request.method === 'OPTIONS') return response.end()
  let body = ''
  request.on('data', (data) => (body += data))
  request.on('end', () => {
    const url = new URL(request.url, 'http://x')
    if (url.pathname.startsWith('/share/')) return shared(request, response, url.pathname)
    for (const [name, value] of new URLSearchParams(body)) url.searchParams.append(name, value)
    const has = (name) => url.searchParams.has(name)
    const param = (name) => url.searchParams.get(name)
    const method = url.pathname.replace('/rest/', '').replace('.view', '')
    const ok = (more = {}) => {
      response.setHeader('content-type', 'application/json')
      response.end(JSON.stringify({ 'subsonic-response': { status: 'ok', version: '1.16.1', type: 'navidrome', serverVersion: '0.64.2', openSubsonic: true, ...more } }))
    }
    switch (method) {
      case 'stream':
      case 'download':
        return send(request, response, param('id'))
      case 'createShare': {
        const share = { id: `share${shares.size + 1}`, ids: url.searchParams.getAll('id'), description: param('description') }
        shares.set(share.id, share)
        return ok({ shares: { share: [{ id: share.id, url: `http://${request.headers.host}/share/${share.id}`, description: share.description }] } })
      }
      case 'getShares':
        return ok({ shares: { share: [...shares.values()].map(({ id, description }) => ({ id, description })) } })
      case 'deleteShare':
        shares.delete(param('id'))
        return ok()
      case 'getUser':
        return ok({ user: { username: param('u'), adminRole: false, streamRole: true, downloadRole: true } })
      case 'getArtists':
        return ok({ artists: { index: [{ name: '#', artist: albums.map((album) => ({ id: album.artistId, name: album.artist, albumCount: 1 })) }] } })
      case 'getAlbumList2':
        return ok({ albumList2: { album: Number(param('offset') ?? 0) ? [] : albums } })
      case 'getAlbum':
        return ok({ album: { ...albums.find((album) => album.id === param('id')), song: songs.filter((song) => song.albumId === param('id')) } })
      case 'getSong':
        return ok({ song: songs.find((song) => song.id === param('id')) })
      case 'search3':
        return ok({ searchResult3: Number(param('songOffset') ?? 0) ? {} : { song: songs, album: albums } })
      case 'getGenres':
        return ok({ genres: {} })
      case 'getScanStatus':
        return ok({ scanStatus: { scanning: false, count: songs.length, lastScan: created } })
      case 'getPlaylists':
        return ok({ playlists: { playlist: [...playlists.values()].filter((playlist) => playlist.owner === param('u')) } })
      case 'getPlaylist':
        return ok({ playlist: { ...playlists.get(param('id')), entry: [] } })
      case 'createPlaylist': {
        const now = new Date().toISOString()
        const playlist = { id: `p${playlists.size + 1}`, name: param('name'), owner: param('u'), public: false, songCount: 0, duration: 0, created: now, changed: now }
        playlists.set(playlist.id, playlist)
        return ok({ playlist })
      }
      case 'updatePlaylist': {
        const playlist = playlists.get(param('playlistId'))
        if (has('comment')) playlist.comment = param('comment')
        if (has('name')) playlist.name = param('name')
        return ok()
      }
      case 'deletePlaylist':
        playlists.delete(param('id'))
        return ok()
      case 'getCoverArt':
        response.setHeader('content-type', 'image/png')
        return response.end(cover(param('id').includes('1') ? 1 : 2))
      default:
        return ok()
    }
  })
})
server.listen(port, () => console.log(`A pretend Navidrome is on port ${port}`))
