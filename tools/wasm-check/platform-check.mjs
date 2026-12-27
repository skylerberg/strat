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
  let key
  const app = await sync.instantiate(await fetch('./sync.wasm'), undefined, {
    root, storageNamespace: 'tests', onEvents() { key = app.poll() }
  })
  localStorage.setItem('unrelated', 'keep')
  check(app.storage() && localStorage.getItem('unrelated') === 'keep', 'storage namespace')
  check(app.render(), 'synchronous render')
  for (const args of [['script', 'title', ''], ['iframe', 'srcdoc', ''], ['div', 'onclick', ''],
    ['a', 'href', 'java\nscript:alert(1)'], ['div', 'style', '']]) {
    check(app.rejected(...args) && root.childNodes.length === 1, 'unsafe mutation ' + args[0])
  }
  const input = root.firstChild
  const press = () => input.dispatchEvent(new KeyboardEvent('keydown', { key: 'Enter', ctrlKey: true, cancelable: true }))
  check(!press() && key === undefined, 'synchronous default action')
  await Promise.resolve()
  check(key === 'Enter', 'deferred notification')
  check(app.graphics() && root.lastChild instanceof SVGSVGElement && root.lastChild.style.width === '10px', 'SVG style')
  check(!press() && app.discard() && press(), 'remove queued listener')
  app.stop()
  check(press() && !root.childNodes.length, 'detached listener')
  check(app.render(), 'remount')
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
    api = await board.instantiate(source, undefined, { root, signal: controller.signal })
  } finally {
    WebAssembly.Instance = Original
  }
  const baseline = raw.strat_live_blocks()
  const running = api.start()
  const select = selector => root.querySelector(selector)
  await until(() => select('form'), 'mount')
  const draft = select('form input')
  draft.value = 'Read'
  check(!select('form').dispatchEvent(new Event('submit', { cancelable: true })), 'form submit')
  await until(() => select('li'), 'new task')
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
