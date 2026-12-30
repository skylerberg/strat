import { inputSource, inputExports } from './input.mjs'
import { featureSource, featureExports } from './features.mjs'
import { persistence, persistenceExports } from './persistence.mjs'
import { observers, subscriptions, waits } from './subscriptions.mjs'
import { files, fileExports } from './files.mjs'
import { streaming, streamServer } from './streaming.mjs'
import { imports, features, webExports } from './web.mjs'
import assert from 'node:assert/strict'
import { execFileSync } from 'node:child_process'
import { readFileSync, writeFileSync, mkdirSync } from 'node:fs'
import { createRequire } from 'node:module'
import { join } from 'node:path'
import { pathToFileURL } from 'node:url'

const sync = `
public fun render() -> Bool can browser.Dom {
  if browser.mount() is Err(_) { return false }
  var batch = browser.Batch.new()
  val id = browser.NodeId(300)
  batch.push(browser.Command.Element(id, tag: "input"))
  batch.push(browser.Command.Attribute(id, name: "type", value: "checkbox"))
  batch.push(browser.Command.Toggle(id, property: browser.Property.Checked, enabled: true))
  batch.push(browser.Command.AddListener(node: id, listener: browser.ListenerId(900), kind: browser.EventKind.KeyDown,
    flags: browser.Flags(prevent_default: true, stop_propagation: false, passive: false, capture: false, once: false)))
  batch.push(browser.Command.Append(parent: browser.root, child: id))
  browser.apply(batch).is_ok() && browser.read_checked(id) == Ok(true) &&
    browser.measure(id) is Ok(rect) && rect.width > 0.0 && browser.viewport() is Ok(size) && size.width > 0.0
}

public fun graphics() -> Bool can browser.apply {
  var batch = browser.Batch.new()
  val id = browser.NodeId(301)
  batch.push(browser.Command.ElementNs(id, namespace: browser.Namespace.Svg, tag: "svg"))
  batch.push(browser.Command.Attribute(id, name: "viewBox", value: "0 0 10 10"))
  batch.push(browser.Command.SetStyle(id, property: "width", value: "10px", important: false))
  batch.push(browser.Command.Append(parent: browser.root, child: id))
  browser.apply(batch).is_ok()
}

public fun link(url: String) -> Bool can browser.apply {
  var batch = browser.Batch.new()
  val id = browser.NodeId(302)
  batch.push(browser.Command.Element(id, tag: "a"))
  batch.push(browser.Command.Attribute(id, name: "href", value: copy(url)))
  batch.push(browser.Command.Attribute(id, name: "rel", value: "opener author"))
  batch.push(browser.Command.Attribute(id, name: "target", value: "_blank"))
  batch.push(browser.Command.SetStyle(id, property: "--gap", value: "4px", important: false))
  batch.push(browser.Command.SetStyle(id, property: "margin-inline", value: "var(--gap)", important: true))
  batch.push(browser.Command.Append(parent: browser.root, child: id))
  browser.apply(batch).is_ok()
}

public fun controls() -> Bool can browser.apply {
  var batch = browser.Batch.new()
  val id = browser.NodeId(303)
  val child = browser.NodeId(304)
  batch.push(browser.Command.Element(id, tag: "dialog"))
  batch.push(browser.Command.Element(id: child, tag: "canvas"))
  batch.push(browser.Command.Attribute(id: child, name: "width", value: "128"))
  batch.push(browser.Command.Append(parent: id, child))
  batch.push(browser.Command.AddListener(node: id, listener: browser.ListenerId(901), kind: browser.EventKind.Named("paint"),
    flags: browser.Flags(prevent_default: false, stop_propagation: false, passive: true, capture: true, once: true)))
  batch.push(browser.Command.Append(parent: browser.root, child: id))
  batch.push(browser.Command.ShowDialog(id, modal: false))
  browser.apply(batch).is_ok()
}

public fun painted() -> Bool can browser.try_next_event {
  browser.try_next_event() is Ok(Some(event)) && event.kind == browser.EventKind.Named("paint") &&
    event.target == Some(browser.NodeId(304)) && browser.try_next_event() == Ok(None)
}

public fun picture() -> Bool can browser.apply, browser.Resources {
  var batch = browser.Batch.new()
  val id = browser.NodeId(305)
  batch.push(browser.Command.Element(id, tag: "img"))
  batch.push(browser.Command.Attribute(id, name: "alt", value: "Preview"))
  batch.push(browser.Command.Attribute(id, name: "srcset", value: "data:image/gif;base64,R0lGODlhAQABAAD/ACwAAAAAAQABAAACADs= 1x"))
  batch.push(browser.Command.Append(parent: browser.root, child: id))
  browser.apply(batch) is Err(Invalid) && browser.apply_resources(batch).is_ok()
}

public fun markup() -> Bool can browser.apply, browser.Resources, browser.UnsafeDom {
  var batch = browser.Batch.new()
  val id = browser.NodeId(306)
  batch.push(browser.Command.Element(id, tag: "article"))
  batch.push(browser.Command.AppendHtml(parent: id, markup: "<b>Trusted</b>"))
  batch.push(browser.Command.Append(parent: browser.root, child: id))
  browser.apply(batch) is Err(Invalid) && browser.apply_resources(batch) is Err(Invalid) && browser.apply_unsafe(batch).is_ok()
}

public fun discard() -> Bool can browser.apply, browser.try_next_event {
  var batch = browser.Batch.new()
  batch.push(browser.Command.Remove(id: browser.NodeId(300)))
  browser.apply(batch).is_ok() && browser.try_next_event() == Ok(None)
}

public fun poll() -> String can browser.try_next_event {
  if browser.try_next_event() is Ok(Some(event)) && event.listener.value == 900 &&
      event.detail is Key(key, modifiers, repeat: _, composing: _) && modifiers == 2 { return copy(key) }
  ""
}

public fun rejected(tag: String, name: String, value: String) -> Bool can browser.apply {
  var batch = browser.Batch.new()
  val id = browser.NodeId(2)
  batch.push(browser.Command.Element(id, tag: copy(tag)))
  batch.push(browser.Command.Append(parent: browser.root, child: id))
  batch.push(browser.Command.Attribute(id, name: copy(name), value: copy(value)))
  browser.apply(batch) is Err(Invalid)
}

public fun storage() -> Bool can browser.Storage {
  for area in [browser.Area.Local, browser.Area.Session] {
    if !browser.set(area, key: "α", value: "β").is_ok() || browser.get(area, key: "α") != Ok(Some("β")) ||
       browser.keys(area) != Ok(["α"]) || !browser.remove(area, key: "α").is_ok() ||
       browser.get(area, key: "α") != Ok(None) || !browser.set(area, key: "b", value: "c").is_ok() ||
       !browser.clear(area).is_ok() || browser.keys(area) != Ok([]) { return false }
  }
  true
}

public fun crash() can panic { panic("platform failure") }
`

const asyncSource = `
public fun frame() -> Float64 can browser.next_frame, panic {
  browser.next_frame().expect("no frame")
}

public fun post(limit: UInt32) -> Bool can browser.fetch_request {
  val request = browser.Request(method: http.Method.Post, url: "/post",
    headers: [http.Header(name: "X-Test", value: "yes")], body: Some([0, 255]),
    mode: browser.Mode.SameOrigin, credentials: browser.Credentials.Omit, redirect: browser.Redirect.Error,
    limit, timeout_ms: 5000)
  val result = browser.fetch_request(request)
  if limit == 1 { return result is Err(TooLarge) }
  result is Ok(response) && response.status == 201 && response.body == [0, 255] &&
    response.headers.contains(http.Header(name: "x-echo", value: "yes"))
}

public fun timed_out() -> Bool can browser.fetch_request {
  val request = browser.Request(method: http.Method.Get, url: "/stall",
    headers: [], body: None, mode: browser.Mode.SameOrigin, credentials: browser.Credentials.Omit,
    redirect: browser.Redirect.Error, limit: 2, timeout_ms: 10)
  browser.fetch_request(request) is Err(TimedOut)
}

public fun navigate() -> Bool can browser.Navigation {
  if !(browser.push("https://example.org/") is Err(Invalid)) { return false }
  if browser.push("/test") is Err(_) || browser.replace("/changed") is Err(_) { return false }
  if !(browser.current() is Ok(page) && page.pathname == "/changed") { return false }
  if browser.back() is Err(_) { return false }
  browser.next_change() is Ok(previous) && previous.pathname == "/"
}

public fun external() -> Bool can browser.connect, browser.connect_external, browser.close {
  val url = "wss://example.org/echo"
  if !(browser.connect(url, protocols: [], max_message_bytes: 4, timeout_ms: 5000) is Err(Invalid)) { return false }
  if !(browser.connect_external("ws://example.org/", protocols: [], max_message_bytes: 4, timeout_ms: 5000) is Err(Invalid)) { return false }
  val Ok(socket) = browser.connect_external(url, protocols: [], max_message_bytes: 4, timeout_ms: 5000) else { return false }
  browser.close(socket, code: 1000, reason: "").is_ok()
}

public opaque type Connection(socket: browser.Socket)

public fun connect() -> Connection can browser.connect, panic {
  Connection(browser.connect("/echo", protocols: [], max_message_bytes: 4, timeout_ms: 5000).expect("connect"))
}

public fun Connection.read(self) -> String can browser.receive, panic {
  val Ok(Some(Text(text))) = browser.receive(self.socket) else { panic("expected text") }
  copy(text)
}

public fun Connection.send(self) -> Bool can browser.send {
  browser.send(self.socket, browser.Message.Text("large")) is Err(TooLarge) &&
    browser.send(self.socket, browser.Message.Text("hé")).is_ok()
}

public fun Connection.echo(self) -> Bool can browser.send, browser.receive {
  val binary = browser.Message.Bytes([0, 255])
  browser.send(self.socket, binary).is_ok() && browser.receive(self.socket) == Ok(Some(binary))
}

public fun Connection.close(move self) -> Bool can browser.close, browser.receive {
  browser.close(self.socket, code: 1000, reason: "").is_ok() && browser.receive(self.socket) is Err(Closed)
}
`

export async function buildPlatform(compiler, directory) {
  mkdirSync(directory, { recursive: true })
  const board = readFileSync(new URL('../../examples/browser-tasks/root.strat', import.meta.url), 'utf8')
  writeFileSync(join(directory, 'root.strat'), imports + 'import standard.http\n' + board + inputSource + sync + asyncSource + features + streaming + files + subscriptions + persistence)
  function build(name, exports, types = []) {
    writeFileSync(join(directory, 'strat.toml'), `[package]
name = "platform"
strat = "0.1"
[browser]
types = ${JSON.stringify(types)}
exports = ${JSON.stringify(exports)}
`)
    execFileSync(compiler, ['build', '--skip-proofs', '--target', 'wasm32-browser', '-C', directory,
      '-o', join(directory, name + '.wasm')], { stdio: ['ignore', 'pipe', 'inherit'] })
  }
  build('sync', [...observers, 'blob_lifetime', 'text_clipboard_supported', 'paint_pixel', 'render', 'graphics', 'link', 'controls', 'painted', 'picture', 'markup', 'discard', 'poll', 'rejected', 'storage', 'crash', 'stop'], ['Watch'])
  assert.doesNotMatch(readFileSync(join(directory, 'sync.mjs'), 'utf8'), /WebAssembly.Suspending|createScheduler|WebSocket/)
  build('board', [...inputExports, ...persistenceExports, ...observers, ...waits, ...webExports, ...fileExports, 'file_slice', 'preview', 'save', 'cancel_save', 'events_stream', 'acknowledge', 'cancel_open', 'scoped_error', 'download_stream', 'Download.cancel', 'Download.read', 'Download.close', 'start', 'stop', 'frame', 'post', 'timed_out', 'navigate', 'external', 'connect', 'Connection.send', 'Connection.read', 'Connection.echo', 'Connection.close'], ['Connection', 'Download', 'Watch'])
  writeFileSync(join(directory, 'root.strat'), featureSource)
  build('form', ['unmounted_form'])
  const form = await import(pathToFileURL(join(directory, 'form.mjs')))
  const api = await form.instantiate(readFileSync(join(directory, 'form.wasm')))
  assert.equal(api.unmounted_form(), true)
  build('features', featureExports)
}

export function servePlatform(server, directory) {
  const streams = streamServer()
  const { WebSocketServer } = createRequire(import.meta.url)('ws')
  const sockets = new WebSocketServer({ server, path: '/echo' })
  sockets.on('connection', socket => {
    socket.on('message', (data, binary) => socket.send(data, { binary }))
  })
  return (request, response) => {
    if (streams(request, response)) return true
    if (request.url === '/popup') {
      response.writeHead(200, { 'Content-Type': 'text/html' }).end(`<script>
        const peer = opener || parent
        addEventListener('message', event => {
          if (event.source === peer && event.origin === location.origin) peer.postMessage(event.data, event.origin)
        })
        peer.postMessage('OK', location.origin)
      </script>`)
      return true
    }
    if (request.url === '/source') {
      response.writeHead(200, { 'Content-Type': 'text/event-stream' }).end('id: 3\nevent: status\ndata: ready\n\n')
      return true
    }
    if (request.url === '/offline/app.mjs') {
      response.writeHead(200, { 'Content-Type': 'text/javascript' }).end("self.addEventListener('install', () => self.skipWaiting())")
      return true
    }
    const name = request.url.slice(1)
    if (/^(board|sync|features)\.(wasm|mjs)$/.test(name)) {
      response.setHeader('Content-Type', name.endsWith('.wasm') ? 'application/wasm' : 'text/javascript')
      response.end(readFileSync(join(directory, name)))
    } else if (/^[a-z]+-check\.mjs$/.test(name) || name === 'worker-entry.mjs') {
      response.setHeader('Content-Type', 'text/javascript')
      response.end(readFileSync(new URL(name, import.meta.url)))
    } else if (name === 'stall') {
      response.writeHead(200)
      response.flushHeaders()
    } else if (name === 'post' && request.method === 'POST') {
      response.writeHead(201, { 'X-Echo': request.headers['x-test'] })
      request.pipe(response)
    } else if (name === 'heading.txt') {
      response.end('Inbox')
    } else return false
    return true
  }
}
