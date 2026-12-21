/**
 * A pretend Navidrome for testing Play on device: two albums of beeps, and
 * playlists that remember their comments.
 *
 *     node navidrome.mjs [port]
 */
import http from 'node:http'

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

const server = http.createServer((request, response) => {
  let body = ''
  request.on('data', (data) => (body += data))
  request.on('end', () => {
    const url = new URL(request.url, 'http://x')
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
      case 'download': {
        const wav = beep(Number(param('id').slice(1)))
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
        return ok({ playlists: { playlist: [...playlists.values()] } })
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
        response.statusCode = 404
        return response.end()
      default:
        return ok()
    }
  })
})
server.listen(port, () => console.log(`A pretend Navidrome is on port ${port}`))
