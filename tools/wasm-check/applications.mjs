import assert from 'node:assert/strict'
import { execFileSync } from 'node:child_process'
import { once } from 'node:events'
import { mkdtempSync, readFileSync, rmSync } from 'node:fs'
import { createServer } from 'node:http'
import { createRequire } from 'node:module'
import { join, resolve } from 'node:path'
import { fileURLToPath } from 'node:url'
import { tmpdir } from 'node:os'

const playwright = createRequire(import.meta.url)('playwright')
const compiler = resolve(process.argv[2])
const applications = { 'browser-workbench': 'workbench', 'browser-tasks': 'board' }
const directory = mkdtempSync(join(tmpdir(), 'strat-applications-'))
const routes = new Map()
const server = createServer((request, response) => {
  const file = routes.get(request.url)
  if (!file) return response.writeHead(404).end()
  response.writeHead(200, { 'Content-Type': file.type }).end(file.contents)
})

function serve(path, type, file) {
  routes.set(path, { type, contents: readFileSync(file) })
}

function build() {
  for (const [example, name] of Object.entries(applications)) {
    const project = new URL('../../examples/' + example + '/', import.meta.url)
    const output = join(directory, name)
    execFileSync(compiler, ['build', '-C', fileURLToPath(project), '--target', 'wasm32-browser', '-o', output + '.wasm'])
    serve('/' + example + '/', 'text/html', new URL('index.html', project))
    serve('/' + example + '/' + name + '.mjs', 'text/javascript', output + '.mjs')
    serve('/' + example + '/' + name + '.wasm', 'application/wasm', output + '.wasm')
  }
  serve('/browser-tasks/heading.txt', 'text/plain', new URL('../../examples/browser-tasks/heading.txt', import.meta.url))
}

async function exercise(page, origin, engine) {
  const errors = []
  page.on('pageerror', error => errors.push(error.message))
  page.setDefaultTimeout(6000)
  await page.goto(origin + '/browser-workbench/')
  const expectText = text => page.getByText(text, { exact: true }).waitFor()
  const field = label => page.getByLabel(label, { exact: true })
  await expectText('Target practice')
  await field('A1').fill('1.5')
  await field('B1').fill('2')
  await expectText('A1 + B1 = 3.5')
  await field('Open source').setInputFiles({ name: 'note.strat', mimeType: 'text/plain', buffer: Buffer.from('val n = 1') })
  await expectText('Loaded source')
  assert.equal(await field('Source').inputValue(), 'val n = 1')
  await field('Source').press('Control+s')
  await expectText('Draft saved')
  await field('Notes').fill('saved offline')
  await expectText('Saved locally')
  await page.reload()
  await expectText('Offline notebook')
  assert.equal(await field('Notes').inputValue(), 'saved offline')
  assert.equal(await field('Source').inputValue(), 'val n = 1')
  await field('Drawing').click()
  const painted = () => page.waitForFunction(() => {
    const canvas = document.querySelector('[aria-label="Drawing"]')
    return canvas.getContext('2d').getImageData(150, 75, 1, 1).data[3] > 0
  })
  await painted()
  await field('Clear').click()
  await page.waitForFunction(() => !document.querySelector('[aria-label="Drawing"]').getContext('2d').getImageData(150, 75, 1, 1).data[3])
  await field('Touch surface').tap()
  await page.getByText(/1 contact\(s\)/).waitFor()
  await field('Play chord').click()
  await expectText('C4 · E4 · G4')
  await page.evaluate(() => {
    const input = Object.assign(new EventTarget(), {
      type: 'input', id: 'keyboard', state: 'connected', connection: 'closed',
      async open() { this.connection = 'open' },
      async close() { this.connection = 'closed' }
    })
    const access = Object.assign(new EventTarget(), {
      inputs: new Map([[input.id, input]]), outputs: new Map(), sysexEnabled: false
    })
    Object.defineProperty(navigator, 'requestMIDIAccess', { configurable: true, value: async () => access })
  })
  await field('Toggle MIDI input').click()
  await expectText('MIDI on · Play a note')
  await page.evaluate(async () => {
    const access = await navigator.requestMIDIAccess()
    const input = access.inputs.get('keyboard')
    input.dispatchEvent(Object.assign(new Event('midimessage'), { data: Uint8Array.of(144, 64, 96) }))
  })
  await expectText('MIDI note 64')
  await field('Toggle MIDI input').click()
  await expectText('MIDI off')
  await page.evaluate(() => { delete navigator.requestMIDIAccess })
  if (await page.evaluate(() => !!document.createElement('canvas').getContext('webgl'))) {
    await field('Rotation').press('End')
    await expectText('Rotation 100%')
    const scene = field('Wireframe model')
    const loss = await scene.evaluateHandle(canvas => canvas.getContext('webgl').getExtension('WEBGL_lose_context'))
    if (await loss.evaluate(extension => !!extension)) {
      await loss.evaluate(extension => extension.loseContext())
      await expectText('WebGL context lost')
      await field('Rotation').press('Home')
      await loss.evaluate(extension => extension.restoreContext())
      await expectText('Rotation 0%')
      await field('Rotation').press('End')
      await expectText('Rotation 100%')
    } else console.log(engine, 'WEBGL_lose_context unavailable')
    await loss.dispose()
  } else console.log(engine, 'WebGL unavailable')
  if (engine === 'chromium') {
    await field('Connect or hang up').click()
    await expectText('Connected locally')
    await page.waitForFunction(() => document.querySelectorAll('video')[1].videoWidth > 0)
    await field('Connect or hang up').click()
    await expectText('Disconnected')
    await field('Range').click()
    await page.waitForFunction(() => !!document.pointerLockElement)
    await field('Range').dispatchEvent('pointermove', { movementX: 50 })
    await field('Range').dispatchEvent('pointerdown', { button: 0, buttons: 1 })
    await expectText('Hit!')
    await page.evaluate(() => document.exitPointerLock())
  }
  await page.evaluate(async () => {
    const { instantiate } = await import('./workbench.mjs')
    const root = document.createElement('div')
    document.body.append(root)
    const api = await instantiate(await fetch('./workbench.wasm'), {root, storageNamespace: 'restart'})
    for (let run = 0; run < 2; run++) {
      const running = api.start()
      const input = root.querySelector('[aria-label="Notes"]')
      input.value = 'run ' + run
      input.dispatchEvent(new Event('input'))
      const deadline = performance.now() + 3000
      while (!root.textContent.includes('Saved locally')) {
        if (performance.now() >= deadline) throw new Error('workbench stopped reading input')
        await new Promise(resolve => setTimeout(resolve, 0))
      }
      api.stop()
      await running
      api.stop()
      if (root.childNodes.length) throw new Error('workbench did not unmount')
    }
    root.remove()
  })
  await page.goto(origin + '/browser-tasks/')
  await field('New task').fill('Check controls')
  await field('New task').press('Enter')
  await field('Completed').check()
  assert.equal(await field('Task').inputValue(), 'Check controls')
  assert.deepEqual(errors, [])
}

try {
  build()
  server.listen(0, '127.0.0.1')
  await once(server, 'listening')
  const origin = 'http://127.0.0.1:' + server.address().port
  for (const engine of ['chromium', 'firefox', 'webkit']) {
    const browser = await playwright[engine].launch(engine === 'chromium' ? {
      channel: process.env.CHROME ? undefined : 'chrome', executablePath: process.env.CHROME,
      args: ['--use-fake-device-for-media-stream', '--use-fake-ui-for-media-stream', '--use-angle=swiftshader']
    } : {})
    const page = await browser.newPage({ hasTouch: true })
    try {
      await exercise(page, origin, engine)
      console.log(engine, 'application checks passed')
    } catch (error) {
      console.error(engine, await page.locator('body').innerText())
      throw error
    } finally {
      await browser.close()
    }
  }
} finally {
  server.close()
  rmSync(directory, { recursive: true, force: true })
}
