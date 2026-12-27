/**
 * Konnekt with a shared device: Kultr in a browser and Kultr on the phone in
 * the simulator, connected with a code, over the real messenger. Each plays
 * its own music on the other: first with servers the other can't reach, so it
 * goes directly, then with share links.
 *
 *     node visit.mjs <folder with the built web player> <folder for pictures> <simulator>
 */
import { execFileSync } from 'node:child_process'
import { createReadStream, existsSync, readFileSync, renameSync, rmSync, writeFileSync } from 'node:fs'
import http from 'node:http'
import { extname, join, normalize } from 'node:path'
import { chromium } from 'playwright'

const [folder, shots, simulator] = process.argv.slice(2)
const PORT = 4180
const APP = 'app.kultr.ios'
const pause = (ms) => new Promise((resolve) => setTimeout(resolve, ms))

let failed = 0
const check = (name, good, note = '') => {
  if (!good) failed++
  console.log(`${good ? 'ok   ' : 'FAIL '} ${name} ${good ? '' : typeof note === 'string' ? note : JSON.stringify(note)}`)
  return good
}
async function until(what, seconds, test) {
  const start = Date.now()
  let last
  for (;;) {
    last = await test()
    if (last?.good ?? last) return check(`${what} (${Date.now() - start} ms)`, true)
    if (Date.now() - start > seconds * 1000) return check(what, false, last)
    await pause(300)
  }
}

// -------------------------------------------------------------- the phone --

const simctl = (...args) => execFileSync('xcrun', ['simctl', ...args], { encoding: 'utf8', maxBuffer: 50_000_000, stdio: ['ignore', 'pipe', 'ignore'] })
/** Where the app and this script leave each other notes: ScreenshotDriver.swift reads them. */
const documents = `${simctl('get_app_container', simulator, APP, 'data').trim()}/Documents`
let orders = 0
/** Tells the phone something, and gets what it is doing. */
async function phone(order = 'look', argument = '') {
  const n = ++orders
  const file = `${documents}/kultr-ready-answer-${n}`
  // Moved there, so it is never read half written.
  writeFileSync(`${documents}/kultr-note`, `${order}\n${argument}`)
  renameSync(`${documents}/kultr-note`, `${documents}/kultr-order-${n}`)
  for (let i = 0; i < 300; i++) {
    if (existsSync(file)) {
      const answer = readFileSync(file, 'utf8')
      rmSync(file)
      if (!answer.startsWith('{')) throw new Error(`the phone, told to ${order}: ${answer}`)
      return JSON.parse(answer)
    }
    await pause(100)
  }
  throw new Error(`the phone never answered to ${order}`)
}
const phoneIs = (what, seconds, test) => until(`phone: ${what}`, seconds, async () => {
  const now = await phone()
  return { ...now, good: Boolean(test(now)) }
})
const picture = (name) => simctl('io', simulator, 'screenshot', `${shots}/visit-${name}.png`)
/** As from the phone's camera or a chat: only typed in, not used yet. */
const openLink = (code, what = 'konnekt') => simctl('openurl', simulator, `kultr://${what}/${code.replace('-', '')}`)

// ------------------------------------------------------------ the browser --

const kinds = { '.html': 'text/html', '.js': 'text/javascript', '.css': 'text/css', '.svg': 'image/svg+xml', '.png': 'image/png', '.json': 'application/json', '.webmanifest': 'application/manifest+json' }
http
  .createServer((request, response) => {
    const path = join(folder, normalize(new URL(request.url, 'http://x').pathname))
    const file = extname(path) && existsSync(path) ? path : join(folder, 'index.html')
    response.setHeader('content-type', kinds[extname(file)] ?? 'application/octet-stream')
    createReadStream(file).pipe(response)
  })
  .listen(PORT)

// Without the flag Chromium hides its address behind a name that only a real network can look up.
// The phone shares this Mac's addresses, so music.test is a server that only the browser finds.
const browser = await chromium.launch({
  args: ['--disable-features=WebRtcHideLocalIpsWithMdns', '--autoplay-policy=no-user-gesture-required', '--host-resolver-rules=MAP music.test 127.0.0.1'],
})

async function newPage(blocked = null) {
  const context = await browser.newContext({ locale: 'en-GB', viewport: { width: 1280, height: 820 } })
  await context.route(/evropiani\.com|api\.github\.com/, (route) => route.abort())
  if (blocked) await context.route(blocked, (route) => route.abort())
  const page = await context.newPage()
  page.on('pageerror', (error) => console.log(`      browser: ${error.message}`))
  page.on('console', (message) => /\[kultr\]/.test(message.text()) && console.log(`      browser: ${message.text().slice(0, 300)}`))
  await page.addInitScript(() => {
    const all = (window.audios = [])
    const make = document.createElement.bind(document)
    const Real = window.Audio
    window.Audio = function (...given) {
      const audio = new Real(...given)
      all.push(audio)
      return audio
    }
    document.createElement = (tag, ...rest) => {
      const made = make(tag, ...rest)
      if (String(tag).toLowerCase() === 'audio') all.push(made)
      return made
    }
  })
  await page.goto(`http://localhost:${PORT}/login`)
  await page.locator('.start__go').click()
  await page.locator('.start').waitFor({ state: 'detached' })
  return page
}

async function web(server, blocked = null) {
  const page = await newPage(blocked)
  await page.locator('#server').fill(server)
  await page.locator('#server').press('Enter')
  // Somebody else on that server: two devices of one person would ask to be linked.
  await page.locator('.step[data-open=true] #username').fill('friend')
  await page.locator('#username').press('Enter')
  await page.locator('.step[data-open=true] #password').fill('demo')
  await page.locator('#password').press('Enter')
  await page.waitForURL((url) => !url.pathname.endsWith('/login'))
  await page.waitForTimeout(4_000)
  // The tour and What's new.
  for (const name of ['Skip', 'Start listening', 'Close']) {
    const button = page.getByRole('button', { name, exact: true }).first()
    if (await button.isVisible().catch(() => false)) await button.click({ timeout: 2_000 }).catch(() => {})
    await page.waitForTimeout(600)
  }
  const button = (scope, name) => scope.getByRole('button', { name, exact: true }).first()
  const sheet = page.locator('.sheet', { has: page.locator('h2', { hasText: 'Konnekt' }) })
  const heard = () => page.evaluate(() => window.audios.filter((audio) => audio.src && !audio.paused).map((audio) => ({ src: audio.src.slice(0, 60), at: audio.currentTime })))
  return {
    page,
    sheet,
    heard,
    button,
    title: () => page.locator('.player__title').first().innerText().catch(() => ''),
    async open() {
      if (!(await sheet.isVisible())) await page.locator('.topbar .devices__button').first().click()
      await sheet.waitFor()
    },
    async close() {
      if (await sheet.isVisible()) await button(sheet, 'Close').click()
    },
    async switchOn() {
      const toggle = sheet.getByRole('switch')
      if ((await toggle.getAttribute('aria-checked')) === 'false') await toggle.click()
    },
    plays: (what, seconds, test = () => true) =>
      until(`browser: ${what}`, seconds, async () => {
        const now = await heard()
        return { now, good: now.some((audio) => audio.at > 1 && test(audio)) }
      }),
    quiet: (what, seconds = 10) =>
      until(`browser: ${what}`, seconds, async () => {
        const now = await heard()
        return { now, good: now.length === 0 }
      }),
    async volume(percent) {
      await page.locator('.player input[type=range]').last().evaluate((slider, part) => {
        Object.getOwnPropertyDescriptor(HTMLInputElement.prototype, 'value').set.call(slider, String(Number(slider.max) * part))
        slider.dispatchEvent(new Event('input', { bubbles: true }))
      }, percent / 100)
    },
    settings: () => page.evaluate(() => JSON.parse(localStorage.getItem('kultr.settings')).state),
    shoot: (name) => page.screenshot({ path: `${shots}/visit-web-${name}.png` }),
  }
}

/** The browser plays an album of its own server and sends it to the phone, by a click on its name. */
async function toPhone(laptop, title) {
  await laptop.close()
  await laptop.page.locator('.sidebar a[href$="/songs"]').click()
  await laptop.page.locator('.trackrow', { hasText: title }).first().dblclick()
  await laptop.plays('plays its own music first', 15)
  await laptop.open()
  await laptop.page.locator('.devices__shared .devices__row').first().click()
  await phoneIs(`plays “${title}” from the browser’s server`, 30, (now) => now.own.playing === 'PLAYING' && now.title === title && now.at > 1_000 && now.own.id?.startsWith('konnekt:'))
  await laptop.quiet('is quiet meanwhile')
  // It closes by itself once the music is there.
  await laptop.sheet.waitFor({ state: 'hidden', timeout: 10_000 })
}

try {
  // ---------------------------------------------------- 1: no way but direct --
  console.log('The browser shows a code. The phone can’t reach its server.')
  let laptop = await web('http://music.test:4533', 'http://127.0.0.1:4533/**')
  await laptop.open()
  await laptop.switchOn()
  await laptop.button(laptop.sheet, 'Show a code').click()
  let code = (await laptop.page.locator('.devices__number--code').innerText()).trim()
  await laptop.shoot('code')
  openLink(code)
  await phoneIs('a link only fills in the code', 15, (now) => now.typed === code && now.visits.length === 0)
  await pause(1_500)
  picture('enter')
  await phone('enter', code)
  await phoneIs('connected', 30, (now) => now.visits.length === 1 && now.visits[0].here)
  await until('browser: lists the phone', 10, () => laptop.page.locator('.devices__shared .devices__row:not(:disabled)').isVisible())
  await pause(1_500)
  picture('list')
  await phone('sheet')

  await toPhone(laptop, 'Meridian')
  await phone('player', 'open')
  await pause(2_500)
  picture('playing')
  await laptop.close()
  await laptop.shoot('remote')
  await laptop.volume(30)
  await phoneIs('its own volume is 30 %', 10, (now) => now.phone === 30)
  console.log(`      ${(await phone()).system ? 'which is the iPhone’s own' : 'which is Kultr’s own: the simulator has no volume to change'}`)
  await laptop.volume(80)
  await laptop.page.locator('.player').getByRole('button', { name: /^Next/ }).first().click()
  await phoneIs('the next song', 20, (now) => now.own.playing === 'PLAYING' && now.title !== 'Meridian' && now.at > 1_000)
  await laptop.open()
  await laptop.page.locator('.devices__group .devices__row').first().click()
  await laptop.plays('has its music back', 15)
  await phoneIs('stopped', 10, (now) => now.own.playing !== 'PLAYING')

  console.log('The phone’s music in the browser, which can’t reach the phone’s server.')
  await phone('play', 'al2')
  await phoneIs('plays its own music first', 20, (now) => now.playing && now.at > 1_000)
  await phone('pick')
  await phoneIs('controls the browser', 30, (now) => now.controlling)
  await laptop.plays('plays it, straight from the phone', 30, (audio) => !audio.src.includes('/share/'))
  await phoneIs('sends it itself', 5, (now) => now.visits[0].serving)
  await laptop.shoot('visitor')
  await phone('sheet', 'open')
  await pause(1_500)
  picture('controlling')
  await phone('volume', '40')
  await until('browser: Kultr’s volume is 40 %', 10, async () => Math.abs((await laptop.settings()).volume - 0.4) < 0.01)
  simctl('launch', simulator, 'com.apple.Preferences')
  await pause(12_000)
  const before = await laptop.title()
  await phone('next')
  await until('browser: another song', 30, async () => (await laptop.title()) !== before)
  await laptop.plays('plays the next song with the phone’s screen elsewhere', 30)
  await pause(12_000)
  await laptop.plays('and goes on', 5, (audio) => audio.at > 8)
  console.log(`      now “${await laptop.title()}”, before “${before}”`)
  simctl('launch', simulator, APP)
  await phone('disconnect')
  await phoneIs('✕ ends it', 10, (now) => now.visits.length === 0 && !now.controlling)
  await until('browser: ended there too', 10, async () => (await laptop.page.locator('.devices__shared').count()) === 0)
  await laptop.quiet('the visitor’s music stops')
  await laptop.page.context().close()

  // -------------------------------------------------------- 2: by share links --
  console.log('Now both reach the other’s server.')
  laptop = await web('http://127.0.0.1:4533')
  await phone('sheet', 'open')
  await phone('code')
  await pause(1_500)
  picture('code')
  code = (await phone()).code
  await laptop.open()
  await laptop.button(laptop.sheet, 'Enter a code').click()
  await laptop.page.locator('.devices__code').fill(code)
  await laptop.sheet.locator('button[type=submit]').click()
  await phoneIs('its code works', 30, (now) => now.visits.length === 1 && now.visits[0].here && now.code === undefined)
  await phone('sheet')
  await toPhone(laptop, 'Neon Rain')
  await laptop.open()
  await laptop.page.locator('.devices__group .devices__row').first().click()
  await laptop.plays('has its music back', 15)
  await phone('play', 'al1')
  await phoneIs('plays its own music first', 20, (now) => now.playing && now.at > 1_000)
  await phone('pick')
  await laptop.plays('plays the phone’s music by its link', 30, (audio) => audio.src.includes('/share/s/'))
  await phoneIs('has nothing to send', 5, (now) => !now.visits[0].serving)
  await laptop.open()
  await laptop.page.locator('.devices__shared .iconbtn').first().click()
  await phoneIs('ended by the browser’s ✕', 10, (now) => now.visits.length === 0 && !now.controlling)
  await laptop.quiet('stops')
  await until('no share link is left', 15, async () => {
    const answer = await (await fetch('http://127.0.0.1:4533/rest/getShares?u=demo&f=json')).json()
    const left = answer['subsonic-response'].shares.share
    return { left, good: left.length === 0 }
  })

  // ------------------------------------------------- 3: a phone without music --
  console.log('A phone that is signed in to nothing.')
  await phone('signout')
  await pause(1_500)
  picture('welcome')
  await laptop.open()
  await laptop.button(laptop.sheet, 'Show a code').click()
  code = (await laptop.page.locator('.devices__number--code').innerText()).trim()
  openLink(code)
  await phone('enter', code)
  await phoneIs('connected without a library', 30, (now) => now.visits.length === 1 && now.visits[0].here)
  await pause(2_000)
  picture('guest')
  await toPhone(laptop, 'Fjord Lights')
  await pause(1_500)
  picture('guest-playing')
  await phone('off')
  await phoneIs('switched off', 10, (now) => !now.on && now.visits.length === 0)
  await until('browser: the phone is gone from the list', 10, async () => (await laptop.page.locator('.devices__shared').count()) === 0)

  // ------------------------------------------------- 4: signing in with a code --
  console.log('The phone shows a code to be signed in, and the browser gives it its login.')
  const enterInBrowser = async (typed) => {
    await laptop.open()
    await laptop.button(laptop.sheet, 'Enter a code').click()
    await laptop.page.locator('.devices__code').fill(typed)
    await laptop.sheet.locator('button[type=submit]').click()
    await laptop.page.getByText(/^Sign in “/).waitFor({ timeout: 30_000 })
  }
  await phone('sheet', 'close')
  await phone('signin')
  await phoneIs('shows a code', 10, (now) => /^\w{5}-\w{5}$/.test(now.code ?? ''))
  await pause(2_000)
  picture('signin-code')
  code = (await phone()).code
  await enterInBrowser(code)
  await phoneIs('says who wants to sign it in', 10, (now) => now.from)
  await laptop.shoot('pass-login')
  await laptop.button(laptop.sheet, 'No').click()
  await phoneIs('was told no', 10, (now) => now.over === 'refused' && now.server === '')
  await pause(1_000)
  picture('signin-refused')
  await phone('signin-again')
  await phoneIs('shows another code', 10, (now) => now.code && now.code !== code)
  await enterInBrowser((await phone()).code)
  await laptop.button(laptop.sheet, 'Yes, sign it in').click()
  await phoneIs('says welcome', 30, (now) => now.greeting === 'friend' && now.server === 'http://127.0.0.1:4533')
  // The browser's note goes after a few seconds, and pictures can take long.
  await until('browser: knows that it worked', 10, () => laptop.page.getByText(/is signed in\.$/).first().isVisible())
  await pause(1_200)
  picture('greeting')
  await phoneIs('and goes on to the library', 15, (now) => !now.greeting)

  console.log('And the other way round.')
  const fresh = await newPage()
  await fresh.getByRole('button', { name: 'Signed in on another device? Use a code' }).click()
  await until('browser: shows a code', 10, async () => /^\w{5}-\w{5}$/.test((await fresh.locator('.login__code').innerText().catch(() => '')).trim()))
  code = (await fresh.locator('.login__code').innerText()).trim()
  openLink(code, 'login')
  await phoneIs('a link only fills in the code', 15, (now) => now.typed === code && !now.new)
  await phone('enter', code)
  await phoneIs('found the new device', 30, (now) => now.new)
  await pause(1_000)
  picture('pass-login')
  await phone('yes')
  await until('browser: says welcome', 30, () => fresh.getByText('Welcome, friend').isVisible())
  await fresh.waitForURL((url) => !url.pathname.endsWith('/login'), { timeout: 15_000 })
  check('browser: signed in', true)
} catch (error) {
  check('no surprises', false, error.stack)
  await Promise.all(browser.contexts().flatMap((context) => context.pages()).map((page, i) => page.screenshot({ path: `${shots}/visit-web-end-${i}.png` }).catch(() => {})))
  picture('end')
  console.log(JSON.stringify(await phone().catch((why) => why.message)))
}
await browser.close()
console.log(failed ? `${failed} failed.` : 'Shared devices work both ways.')
process.exit(failed ? 1 : 0)
