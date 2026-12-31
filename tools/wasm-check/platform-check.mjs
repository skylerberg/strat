import { checkInput } from './input-check.mjs'
import { checkFeatures } from './feature-check.mjs'
import { checkPersistence } from './persistence-check.mjs'
import { checkPolling, checkWaits, checkSocketEnd } from './subscription-check.mjs'
import { checkBlobUrls, checkDownloads, checkSelectedFiles } from './file-check.mjs'
import { checkStreams } from './stream-check.mjs'
import { checkWeb } from './web-check.mjs'
import * as sync from './sync.mjs'
import * as board from './board.mjs'

function check(condition, message) {
  if (!condition) throw new Error(message)
}

async function until(condition, message) {
  const deadline = performance.now() + 3000
  while (!condition()) {
    if (performance.now() > deadline) throw new Error(message)
    await new Promise(resolve => setTimeout(resolve, 0))
  }
}

export async function checkPlatform() {
  const root = document.createElement('main')
  document.body.append(root)
  await checkFeatures(check)
  await checkPolling(sync, root, check, until)
  let key
  const failures = []
  const app = await sync.instantiate(await fetch('./sync.wasm'), {
    root, storageNamespace: 'tests', onDomError: error => failures.push(error), onEvents() { key = app.poll() }
  })
  localStorage.setItem('unrelated', 'keep')
  check(app.storage() && localStorage.getItem('unrelated') === 'keep', 'storage namespace')
  check(app.text_clipboard_supported() === !!globalThis.ClipboardItem?.supports?.('text/plain'), 'synchronous clipboard query')
  checkBlobUrls(app, check)
  check(app.render(), 'synchronous render')
  for (const args of [['script', 'title', ''], ['iframe', 'srcdoc', ''], ['div', 'onclick', ''],
    ['a', 'href', 'java\nscript:alert(1)'], ['div', 'style', ''], ['div', 'oNcLiCk', ''], ['x-component', 'id', 'test'], ['img', 'src', '/x']]) {
    check(app.rejected(...args) && root.childNodes.length === 1, 'unsafe mutation ' + args[0])
  }
  check(!failures.length, 'DOM failures are deferred')
  await Promise.resolve()
  const attribute = failures.find(error => error.reason === 'forbidden-attribute')
  check(attribute.phase === 'validation' && attribute.command === 'Attribute' && attribute.index === 2 &&
    attribute.node === 2, 'rejected attribute location')
  check(!JSON.stringify(failures).includes('alert(1)'), 'omit DOM payloads')
  const input = root.firstChild
  const press = () => input.dispatchEvent(new KeyboardEvent('keydown', { key: 'Enter', ctrlKey: true, cancelable: true }))
  check(!press() && key === undefined, 'synchronous default action')
  await Promise.resolve()
  check(key === 'Enter', 'deferred notification')
  check(app.graphics() && root.lastChild instanceof SVGSVGElement && root.lastChild.style.width === '10px', 'SVG style')
  const external = 'https://example.org/docs'
  check(app.link(external), 'external link')
  const link = root.querySelector('a')
  check(link.href === external && link.relList.contains('noopener') && link.relList.contains('noreferrer') &&
    !link.relList.contains('opener') && link.relList.contains('author'), 'link relation')
  check(link.style.getPropertyValue('--gap') === '4px' && link.style.getPropertyPriority('margin-inline') === 'important', 'CSS declaration')
  check(app.picture() && root.querySelector('img').srcset.endsWith(' 1x'), 'responsive image')
  check(app.controls() && root.querySelector('dialog').open, 'dialog')
  const canvas = root.querySelector('canvas')
  check(canvas.width === 128, 'canvas width')
  check(app.paint_pixel(), 'Canvas 2D drawing and pixel transfer')
  canvas.dispatchEvent(new Event('paint'))
  canvas.dispatchEvent(new Event('paint'))
  check(app.painted(), 'capturing named listener fires once')
  check(app.markup() && root.querySelector('article b').textContent === 'Trusted', 'explicit trusted HTML')
  check(!press() && app.discard() && press(), 'remove queued listener')
  app.stop()
  check(press() && !root.childNodes.length, 'detached listener')
  check(app.render(), 'remount')
  const append = root.insertBefore
  root.insertBefore = () => { throw new Error('private text') }
  try {
    check(!app.rejected('div', 'title', 'safe') && !root.childNodes.length, 'mutation failure unmounts')
    await Promise.resolve()
    const failure = failures.at(-1)
    check(failure.phase === 'mutation' && failure.index === 1 && failure.command === 'Append' &&
      failure.node === 0 && failure.reason === 'mutation-failed', 'failed mutation location')
  } finally {
    root.insertBefore = append
  }
  check(app.render(), 'remount after failed mutation')
  try { app.crash() } catch (error) { check(error.message.includes('platform failure'), 'panic') }
  check(!root.childNodes.length, 'failure cleanup')

  const controller = new AbortController()
  const source = await WebAssembly.compileStreaming(fetch('./board.wasm'))
  const Original = WebAssembly.Instance
  let raw, api
  WebAssembly.Instance = class extends Original {
    get exports() { return raw = super.exports }
  }
  try {
    api = await board.instantiate(source, { root, storageNamespace: 'records', signal: controller.signal })
  } finally {
    WebAssembly.Instance = Original
  }
  const baseline = raw.strat_live_blocks()
  await checkPersistence(api, board.instantiate, source, check)
  check(raw.strat_live_blocks() === baseline, 'persistence allocations')
  await checkWaits(api, root, check)
  await checkSocketEnd(api, check)
  check(raw.strat_live_blocks() === baseline, 'subscription allocations')
  await checkSelectedFiles(api, board.instantiate, source, check)
  await checkDownloads(api, check)
  check(raw.strat_live_blocks() === baseline, 'download allocations')
  await checkStreams(api, check)
  check(raw.strat_live_blocks() === baseline, 'stream allocations')
  await checkInput(api, root, check)
  check(raw.strat_live_blocks() === baseline, 'input allocations')
  await checkWeb(api, root, check)
  check(raw.strat_live_blocks() === baseline, 'web API allocations')
  const running = api.start()
  const select = selector => root.querySelector(selector)
  await until(() => select('form'), 'mount')
  const stream = api.events_stream()
  await until(() => select('output')?.textContent === 'hé', 'first SSE before EOF')
  const draft = select('form input')
  draft.value = 'Read'
  check(!select('form').dispatchEvent(new Event('submit', { cancelable: true })), 'form submit')
  await until(() => select('li'), 'new task')
  check(await api.acknowledge() && await stream, 'SSE after acknowledgement')
  const editor = select('li input:not([type])')
  editor.focus()
  editor.value = 'Read more'
  editor.setSelectionRange(3, 3)
  editor.dispatchEvent(new InputEvent('input'))
  const checkbox = select('[type=checkbox]')
  checkbox.click()
  await until(() => select('.done') && select('h1').textContent === 'Inbox', 'loading while editing')
  check(editor.selectionStart === 3 && document.activeElement === editor, 'preserve caret')
  const filter = select('[aria-label="Filter tasks"]')
  filter.value = 'missing'
  filter.dispatchEvent(new InputEvent('input'))
  await until(() => select('li').hidden, 'filter')
  filter.value = ''
  filter.dispatchEvent(new InputEvent('input'))
  await until(() => !select('li').hidden, 'clear filter')
  select('li button').click()
  await until(() => !select('li'), 'delete task')
  api.stop()
  await running
  check(!root.childNodes.length && raw.strat_live_blocks() === baseline, 'unmount allocations')
  check(await api.post(2) && await api.post(1), 'bounded POST')
  check(await api.timed_out(), 'request timeout')
  check(await api.navigate(), 'navigation')
  const NativeSocket = globalThis.WebSocket
  const attempts = []
  try {
    globalThis.WebSocket = class {
      constructor(url) {
        attempts.push(url.href)
        queueMicrotask(() => this.onopen())
      }
      close() {}
    }
    check(await api.external() && String(attempts) === 'wss://example.org/echo', 'external socket grant')
  } finally {
    globalThis.WebSocket = NativeSocket
  }
  const socket = await api.connect()
  const read = socket.read()
  check(socket.send() && await read === 'hé', 'duplex socket')
  check(await socket.echo() && await socket.close(), 'binary echo and close')
  const frames = await Promise.all([api.frame(), api.frame()])
  check(Number.isFinite(frames[0]) && frames[1] >= frames[0], 'animation')
  check(raw.strat_live_blocks() === baseline, 'platform allocations')
  const pending = api.start()
  await until(() => select('form'), 'second mount')
  const frame = api.frame()
  controller.abort()
  await frame.then(() => { throw new Error('expected frame abort') }, error => check(error.name === 'AbortError', 'frame abort'))
  await pending.then(() => { throw new Error('expected abort') }, error => check(error.name === 'AbortError', 'abort reason'))
  check(!root.childNodes.length, 'abort cleanup')
  root.remove()
}
