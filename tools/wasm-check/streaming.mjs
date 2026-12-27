export const streaming = `
fn stream_request(url: String) -> browser.StreamRequest {
  browser.StreamRequest(method: http.Method.Post, url: copy url, headers: [], body: Some([1, 2]),
    mode: browser.Mode.SameOrigin, credentials: browser.Credentials.Omit, redirect: browser.Redirect.Error)
}

fn limits() -> browser.StreamLimits {
  browser.StreamLimits(max_bytes: None, headers_ms: 5000, idle_ms: 5000, total_ms: None)
}

public fn events_stream() -> Bool can browser.Streaming, browser.apply, run_forever {
  let result: Result[Bool, browser.Error] = browser.with_response(stream_request("/events"), limits(), fn(response) {
    if response.status != 200 || response.redirected || !response.url.ends_with("/events") ||
      !response.headers.contains(http.Header(name: "content-type", value: "text/event-stream")) { return Ok(false) }
    var events = browser.EventStream.new(response.body, line_limit: 128, event_limit: 256)
    let Some(first) = mut events.next()? else { return Ok(false) }
    if first.data != "hé" || first.id != Some("7") { return Ok(false) }
    var batch = browser.Batch.new()
    let output = browser.NodeId(700)
    element(mut batch, browser.root, output, "output")
    mut batch.push(browser.Command.Text(id: browser.NodeId(701), text: copy first.data))
    mut batch.push(browser.Command.Append(parent: output, child: browser.NodeId(701)))
    browser.apply(batch)?
    let Some(last) = mut events.next()? else { return Ok(false) }
    Ok(last.data == "end" && last.id == Some("7") && mut events.next()? is None)
  })
  result == Ok(true)
}

public fn acknowledge() -> Bool can browser.fetch {
  browser.fetch("/ack", limit: 0, timeout_ms: 5000).is_ok()
}

public fn cancel_open() -> Bool can browser.open_response, tasks.Run, panic {
  concurrent {
    {
      if !(browser.open_response(stream_request("/pending"), limits()) is Err(Cancelled)) {
        panic("expected open cancellation")
      }
    }
    return true
  }
  false
}

public fn scoped_error() -> Bool can browser.Streaming {
  let result: Result[Bool, browser.Error] = browser.with_response(stream_request("/pending"), limits(), fn(_) {
    Err(browser.Error.Invalid)
  })
  result is Err(Invalid)
}

public opaque type Download(body: browser.ResponseBody)

public fn download_stream(url: String, limit: UInt64, idle: UInt32) -> Download can browser.open_response, panic {
  var policy = limits()
  policy.max_bytes = Some(limit)
  policy.idle_ms = idle
  let response = browser.open_response(stream_request(url), policy).expect("stream open failed")
  Download(response.body)
}

public fn Download.read(self, count: UInt32) -> String can browser.read_into {
  var buffer: List[UInt8] = [65]
  match browser.read_into(self.body, mut buffer, max_bytes: count) {
    Ok(size) => if size + 1 == buffer.length() { String.from_utf8(own buffer).unwrap_or("invalid text") } else { "wrong count" }
    Err(error) => if buffer != [65] { "buffer changed" } else {
      match error {
        Closed => "closed"
        Busy => "busy"
        TimedOut => "timeout"
        TooLarge => "limit"
        Invalid => "invalid"
        _ => "other"
      }
    }
  }
}

public fn Download.cancel(self) -> Bool can browser.read_into, tasks.Run, panic {
  concurrent {
    {
      var bytes: List[UInt8] = [1]
      if !(browser.read_into(self.body, mut bytes, max_bytes: 1) is Err(Cancelled)) || bytes != [1] {
        panic("expected read cancellation")
      }
    }
    return true
  }
  false
}

public fn Download.close(self) -> Bool can browser.close_body { browser.close_body(self.body).is_ok() }
`

export function streamServer() {
  let waiting
  return (request, response) => {
    switch (request.url) {
      case '/events':
        if (request.method !== 'POST') return false
        waiting = response
        response.writeHead(200, { 'Content-Type': 'text/event-stream' })
        response.write(Buffer.from('id: 7\r\ndata: h'))
        response.write(Buffer.from([195]))
        response.write(Buffer.from([169, 13, 13]))
        break
      case '/ack':
        if (!waiting) return false
        waiting.end('data: end\n\n')
        waiting = undefined
        response.end()
        break
      case '/letters':
        response.end('abcdef')
        break
      default: return false
    }
    return true
  }
}
