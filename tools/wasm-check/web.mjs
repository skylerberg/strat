export const imports = `use standard.browser.canvas
use standard.browser.media
use standard.browser.transfer
use standard.browser.webgl
`

export const features = `
let pixel: canvas.Region = canvas.Region(x: 0, y: 0, width: 1, height: 1)
let drawing: browser.NodeId = browser.NodeId(304)

public fn paint_pixel() -> Bool can browser.Canvas {
  let red = canvas.Paint.Solid("#ff0000")
  let rect = browser.Rect(x: 0.0, y: 0.0, width: 2.0, height: 2.0)
  let commands = [
    canvas.Command.Save, canvas.Command.FillStyle(own red), canvas.Command.FillRect(rect), canvas.Command.Restore,
  ]
  if browser.draw(drawing, commands) is Err(_) { return false }
  if browser.canvas_pixels(drawing, pixel) != Ok([255, 0, 0, 255]) { return false }
  if !(browser.measure_text(drawing, "M") is Ok(metrics) && metrics.width > 0.0) { return false }
  let write = canvas.Command.Pixels(region: pixel, rgba: [1, 2, 3, 255])
  browser.draw(drawing, [write]).is_ok() && browser.canvas_pixels(drawing, pixel) == Ok([1, 2, 3, 255])
}

let surface: browser.NodeId = browser.NodeId(400)
let video: browser.NodeId = browser.NodeId(401)
let drop: browser.NodeId = browser.NodeId(402)
let gpu: browser.NodeId = browser.NodeId(403)

public fn stage() -> Bool can browser.Dom, browser.matches_media {
  if browser.mount() is Err(_) { return false }
  var batch = browser.Batch.new()
  element(mut batch, browser.root, surface, "canvas")
  element(mut batch, browser.root, gpu, "canvas")
  element(mut batch, browser.root, video, "video")
  element(mut batch, browser.root, drop, "section")
  mut batch.push(aria.attribute(drop, aria.Attribute.Role(aria.Role.Status)))
  mut batch.push(aria.attribute(drop, aria.Attribute.Live(aria.Live.Polite)))
  mut batch.push(browser.Command.DragData(id: drop, entries: [transfer.Entry(mime: "text/plain", value: "source")]))
  mut batch.push(browser.Command.DropEffect(id: drop, effect: transfer.Effect.Copy))
  let flags = browser.Flags(prevent_default: true, stop_propagation: false, passive: false, capture: false, once: false)
  mut batch.push(browser.Command.AddListener(node: drop, listener: browser.ListenerId(501), kind: browser.EventKind.Drop, flags))
  mut batch.push(browser.Command.AddListener(node: drop, listener: browser.ListenerId(502), kind: browser.EventKind.DragOver, flags))
  listen(mut batch, drop, browser.EventKind.DragStart)
  browser.apply(batch).is_ok() && browser.matches_media("all") == Ok(true)
}

public fn triangle() -> String can browser.WebGL {
  let version = webgl.Version.WebGL1
  let program = webgl.Program(0)
  let buffer = webgl.Buffer(0)
  let vertex = "attribute vec2 pos; void main() { gl_Position = vec4(pos, 0.0, 1.0); }"
  let fragment = "precision mediump float; uniform vec4 color; void main() { gl_FragColor = color; }"
  let commands = [
    webgl.Command.Link(program, vertex: copy vertex, fragment: copy fragment),
    webgl.Command.Use(program),
    webgl.Command.Vertices(buffer, data: [-1.0, -1.0, 3.0, -1.0, -1.0, 3.0], usage: webgl.Usage.Static),
    webgl.Command.Attribute(buffer, name: "pos", components: 2, stride: 0, offset: 0),
    webgl.Command.SetUniform(name: "color", value: webgl.Uniform.Vec4(x: 0.0, y: 1.0, z: 0.0, w: 1.0)),
    webgl.Command.Draw(primitive: webgl.Primitive.Triangles, first: 0, count: 3),
    webgl.Command.DeleteBuffer(buffer),
    webgl.Command.DeleteProgram(program),
  ]
  match browser.render_gl(gpu, version, commands) {
    Err(Unsupported) => "unsupported"
    Err(_) => "render error"
    Ok(Failed(index, message)) => "\${index} \${message}"
    Ok(Complete) => if browser.gl_pixels(gpu, version, pixel) == Ok([0, 255, 0, 255]) { "green" } else { "wrong color" }
  }
}

public fn png(limit: UInt32) -> List[UInt8] can browser.encode_canvas {
  browser.encode_canvas(surface, canvas.Format.Png, quality: 1.0, limit).unwrap_or([])
}

public fn playback() -> Bool can browser.Media {
  browser.media_control(video, media.Command.Muted(true)).is_ok() &&
    browser.media_control(video, media.Command.Volume(0.25)).is_ok() &&
    browser.playback(video) is Ok(info) && info.muted && info.volume == 0.25 && info.paused
}

public fn play_denied() -> Bool can browser.play { browser.play(video) is Err(Denied) }
public fn capture() -> Bool can browser.start_capture { browser.start_capture(video, media.Source.Camera).is_ok() }
public fn release_camera() -> Bool can browser.stop_capture { browser.stop_capture(video).is_ok() }
public fn expand() -> Bool can browser.fullscreen { browser.fullscreen(Some(video)).is_ok() }

public fn clipboard() -> Bool can browser.Clipboard {
  let text = transfer.Content.Text("hé")
  browser.write_clipboard(text).is_ok() && browser.read_clipboard(transfer.Format.Text, limit: 3) == Ok(text) &&
    browser.read_clipboard(transfer.Format.Text, limit: 2) is Err(TooLarge)
}

public fn dragged() -> Bool can browser.try_next_event {
  browser.try_next_event() is Ok(Some(event)) && event.kind is DragStart &&
    browser.try_next_event() is Ok(Some(over)) && over.kind is DragOver
}

public fn dropped() -> UInt32 can browser.try_next_event, panic {
  if browser.try_next_event() is Ok(Some(event)) && event.kind is Drop &&
     event.detail is Transfer(data) && data.text == "example" && data.files is Some(Drop(ticket)) {
    return ticket
  }
  panic("expected drop")
}

public fn file_bytes(ticket: UInt32) -> List[UInt8] can browser.Uploads {
  let source = transfer.Source.Drop(ticket)
  let Ok(files) = browser.selected_files(drop, source) else { return [] }
  if !(files.first() is Some(file) && file.name == "data.bin" && file.size == 3) { return [] }
  if !(browser.read_file(drop, source, index: 0, limit: 2) is Err(TooLarge)) { return [] }
  browser.read_file(drop, source, index: 0, limit: 3).unwrap_or([])
}
`

export const webExports = ['stage', 'triangle', 'png', 'playback', 'play_denied', 'capture', 'release_camera',
  'expand', 'clipboard', 'dragged', 'dropped', 'file_bytes']
