import assert from 'node:assert/strict'
import { execFileSync } from 'node:child_process'
import { readFileSync, writeFileSync, mkdirSync } from 'node:fs'
import { createRequire } from 'node:module'
import { join } from 'node:path'

const sync = `
public fn render() -> Bool can browser.Dom {
  if browser.mount() is Err(_) { return false }
  var batch = browser.Batch.new()
  let id = browser.NodeId(300)
  mut batch.push(browser.Command.Element(id, tag: "input"))
  mut batch.push(browser.Command.Attribute(id, name: "type", value: "checkbox"))
  mut batch.push(browser.Command.Toggle(id, property: browser.Property.Checked, enabled: true))
  mut batch.push(browser.Command.AddListener(node: id, listener: browser.ListenerId(900), kind: browser.EventKind.KeyDown,
    flags: browser.Flags(prevent_default: true, stop_propagation: false, passive: false)))
  mut batch.push(browser.Command.Append(parent: browser.root, child: id))
  browser.apply(batch).is_ok() && browser.read_checked(id) == Ok(true) &&
    browser.measure(id) is Ok(rect) && rect.width > 0.0 && browser.viewport() is Ok(size) && size.width > 0.0
}

public fn graphics() -> Bool can browser.apply {
  var batch = browser.Batch.new()
  let id = browser.NodeId(301)
  mut batch.push(browser.Command.ElementNs(id, namespace: browser.Namespace.Svg, tag: "svg"))
  mut batch.push(browser.Command.Attribute(id, name: "viewBox", value: "0 0 10 10"))
  mut batch.push(browser.Command.SetStyle(id, property: browser.Style.Width, value: "10px"))
  mut batch.push(browser.Command.Append(parent: browser.root, child: id))
  browser.apply(batch).is_ok()
}

public fn discard() -> Bool can browser.apply, browser.try_next_event {
  var batch = browser.Batch.new()
  mut batch.push(browser.Command.Remove(id: browser.NodeId(300)))
  browser.apply(batch).is_ok() && browser.try_next_event() == Ok(None)
}

public fn poll() -> String can browser.try_next_event {
  if browser.try_next_event() is Ok(Some(event)) && event.listener.value == 900 &&
      event.detail is Key(key, modifiers, repeat: _, composing: _) && modifiers == 2 { return copy key }
  ""
}

public fn rejected(tag: String, name: String, value: String) -> Bool can browser.apply {
  var batch = browser.Batch.new()
  let id = browser.NodeId(2)
  mut batch.push(browser.Command.Element(id, tag: copy tag))
  mut batch.push(browser.Command.Append(parent: browser.root, child: id))
  mut batch.push(browser.Command.Attribute(id, name: copy name, value: copy value))
  browser.apply(batch) is Err(Invalid)
}

public fn storage() -> Bool can browser.Storage {
  for area in [browser.Area.Local, browser.Area.Session] {
    if !browser.set(area, key: "α", value: "β").is_ok() || browser.get(area, key: "α") != Ok(Some("β")) ||
       browser.keys(area) != Ok(["α"]) || !browser.remove(area, key: "α").is_ok() ||
       browser.get(area, key: "α") != Ok(None) || !browser.set(area, key: "b", value: "c").is_ok() ||
       !browser.clear(area).is_ok() || browser.keys(area) != Ok([]) { return false }
  }
  true
}

public fn crash() can panic { panic("platform failure") }
`

const asyncSource = `
public fn frame() -> Float64 can browser.next_frame, panic {
  browser.next_frame().expect("no frame")
}

public fn post(limit: UInt32) -> Bool can browser.fetch_request {
  let request = browser.Request(method: http.Method.Post, url: "/post",
    headers: [http.Header(name: "X-Test", value: "yes")], body: Some([0, 255]),
    mode: browser.Mode.SameOrigin, credentials: browser.Credentials.Omit, redirect: browser.Redirect.Error,
    limit, timeout_ms: 5000)
  let result = browser.fetch_request(request)
  if limit == 1 { return result is Err(TooLarge) }
  result is Ok(response) && response.status == 201 && response.body == [0, 255] &&
    response.headers.contains(http.Header(name: "x-echo", value: "yes"))
}

public fn timed_out() -> Bool can browser.fetch_request {
  let request = browser.Request(method: http.Method.Get, url: "/stall",
    headers: [], body: None, mode: browser.Mode.SameOrigin, credentials: browser.Credentials.Omit,
    redirect: browser.Redirect.Error, limit: 2, timeout_ms: 10)
  browser.fetch_request(request) is Err(TimedOut)
}

public fn navigate() -> Bool can browser.Navigation {
  if !(browser.push("https://example.org/") is Err(Invalid)) { return false }
  if browser.push("/test") is Err(_) || browser.replace("/changed") is Err(_) { return false }
  if !(browser.current() is Ok(page) && page.pathname == "/changed") { return false }
  if browser.back() is Err(_) { return false }
  browser.next_change() is Ok(previous) && previous.pathname == "/"
}

public opaque type Connection(socket: browser.Socket)

public fn connect() -> Connection can browser.connect, panic {
  Connection(browser.connect("/echo", protocols: [], max_message_bytes: 4, timeout_ms: 5000).expect("connect"))
}

public fn Connection.read(self) -> String can browser.receive, panic {
  let Ok(Some(Text(text))) = browser.receive(self.socket) else { panic("expected text") }
  copy text
}

public fn Connection.send(self) -> Bool can browser.send {
  browser.send(self.socket, browser.Message.Text("large")) is Err(TooLarge) &&
    browser.send(self.socket, browser.Message.Text("hé")).is_ok()
}

public fn Connection.echo(self) -> Bool can browser.send, browser.receive {
  let binary = browser.Message.Bytes([0, 255])
  browser.send(self.socket, binary).is_ok() && browser.receive(self.socket) == Ok(Some(binary))
}

public fn Connection.close(own self) -> Bool can browser.close, browser.receive {
  browser.close(self.socket, code: 1000, reason: "").is_ok() && browser.receive(self.socket) is Err(Closed)
}
`

export function buildPlatform(compiler, directory) {
  mkdirSync(directory, { recursive: true })
  const board = readFileSync(new URL('../../examples/browser-tasks/root.strat', import.meta.url), 'utf8')
  writeFileSync(join(directory, 'root.strat'), 'use standard.http\n' + board + sync + asyncSource)
  function build(name, exports) {
    writeFileSync(join(directory, 'strat.toml'), `[package]
name = "platform"
strat = "0.1"
[browser]
types = ${JSON.stringify(exports.includes("connect") ? ["Connection"] : [])}
exports = ${JSON.stringify(exports)}
`)
    execFileSync(compiler, ['build', '--skip-proofs', '--dev', '--target', 'wasm32-browser', '-C', directory,
      '-o', join(directory, name + '.wasm')], { stdio: ['ignore', 'pipe', 'inherit'] })
  }
  build('sync', ['render', 'graphics', 'discard', 'poll', 'rejected', 'storage', 'crash', 'stop'])
  assert.doesNotMatch(readFileSync(join(directory, 'sync.mjs'), 'utf8'), /WebAssembly.Suspending|createScheduler|WebSocket/)
  build('board', ['start', 'stop', 'frame', 'post', 'timed_out', 'navigate', 'connect', 'Connection.send', 'Connection.read', 'Connection.echo', 'Connection.close'])
}

export function servePlatform(server, directory) {
  const { WebSocketServer } = createRequire(import.meta.url)('ws')
  const sockets = new WebSocketServer({ server, path: '/echo' })
  sockets.on('connection', socket => {
    socket.on('message', (data, binary) => socket.send(data, { binary }))
  })
  return (request, response) => {
    const name = request.url.slice(1)
    if (/^(board|sync)\.(wasm|mjs)$/.test(name)) {
      response.setHeader('Content-Type', name.endsWith('.wasm') ? 'application/wasm' : 'text/javascript')
      response.end(readFileSync(join(directory, name)))
    } else if (name === 'platform-check.mjs') {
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
