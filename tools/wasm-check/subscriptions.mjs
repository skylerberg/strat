export const subscriptions = `
let container: browser.NodeId = browser.NodeId(101)
let observed: browser.NodeId = browser.NodeId(102)
let sibling: browser.NodeId = browser.NodeId(103)

public fn mount_observers() -> Bool can browser.mount, browser.apply {
  if browser.mount() is Err(_) { return false }
  var batch = browser.Batch.new()
  element(mut batch, browser.root, container, "div")
  element(mut batch, container, observed, "div")
  element(mut batch, browser.root, sibling, "div")
  mut batch.push(browser.Command.SetStyle(id: observed, property: "width", value: "64px", important: false))
  mut batch.push(browser.Command.SetStyle(id: observed, property: "height", value: "32px", important: false))
  listen(mut batch, browser.root, browser.EventKind.PointerMove)
  mut batch.push(browser.Command.AddListener(node: browser.root, listener: browser.ListenerId(1), kind: browser.EventKind.Click, flags: browser.listen))
  browser.apply(batch).is_ok()
}

public fn remove_container() -> Bool can browser.apply {
  var batch = browser.Batch.new()
  mut batch.push(browser.Command.Remove(id: container))
  browser.apply(batch).is_ok()
}

public fn pointer() -> String can browser.try_next_event {
  let Ok(Some(event)) = browser.try_next_event() else { return "" }
  let Some(node) = event.target else { return "" }
  if event.kind is Click { return "click" }
  if event.detail is Pointer(pointer_id, ..) { return "\${node.value}/\${pointer_id}" }
  ""
}

public opaque type Watch(subscription: browser.Subscription)

public fn resize() -> Watch can browser.observe_resize, panic {
  Watch(browser.observe_resize(observed, browser.ResizeBox.Content).expect("resize"))
}

public fn intersection() -> Watch can browser.observe_intersection, panic {
  Watch(browser.observe_intersection(observed, browser.viewport_intersection).expect("intersection"))
}

public fn mutations(other: Bool) -> Watch can browser.observe_mutations, panic {
  let options = browser.MutationOptions(children: true, attributes: true, text: true, subtree: true)
  Watch(browser.observe_mutations(if other { sibling } else { observed }, options).expect("mutations"))
}

fn describe(change: browser.Observation) -> String {
  match change {
    Resized(node, content, sizes) => {
      if node == observed && sizes.first() is Some(size) && size.inline_size == content.width && content.height == 32.0 {
        if content.width == 64.0 { "initial" } else if content.width == 96.0 { "resized" } else { "intermediate" }
      } else { "unexpected size" }
    }
    Intersection(node, intersecting, ratio, bounds, root_bounds, ..) => {
      if node == observed && intersecting && ratio > 0.0 && bounds.height == 32.0 && root_bounds is Some(_) { "visible" } else { "hidden" }
    }
    Page(event) => copy event.name
    Position(_) | Sensor(_) => "sensor"
    Performance(_) => "timing"
    Usb(connected: _, descriptor: _) => "usb"
    Mutations(records) => {
      var names = ""
      for record in records {
        if record is Attribute(target, name, ..) { mut names.push("\${target.value}/\${name} ") }
      }
      own names
    }
  }
}

fn failure_name(error: browser.Error) -> String {
  match error {
    Closed => "closed"
    Busy => "busy"
    Overflow => "overflow"
    _ => "failure"
  }
}

public fn Watch.poll(self) -> String can browser.try_next_observation {
  match browser.try_next_observation(self.subscription) {
    Ok(Some(change)) => describe(change)
    Ok(None) => ""
    Err(error) => failure_name(error)
  }
}

public fn Watch.wait(self) -> String can browser.next_observation {
  match browser.next_observation(self.subscription) {
    Ok(change) => describe(change)
    Err(error) => failure_name(error)
  }
}

public fn Watch.cancel(self) -> Bool can browser.next_observation, tasks.Run, panic {
  concurrent {
    {
      if !(browser.next_observation(self.subscription) is Err(Cancelled)) { panic("expected cancelled wait") }
    }
    return true
  }
  false
}

public fn Watch.stop(self) -> Bool can browser.unsubscribe { browser.unsubscribe(self.subscription).is_ok() }

public fn poll_history() -> String can browser.try_next_change {
  match browser.try_next_change() {
    Ok(Some(page)) => copy page.hash
    Ok(None) => ""
    Err(error) => failure_name(error)
  }
}

public fn stop_history() -> Bool can browser.stop_changes { browser.stop_changes().is_ok() }
public fn wait_history() -> Bool can browser.next_change { browser.next_change() is Err(Closed) }

public fn Connection.next(self) -> String can browser.receive {
  match browser.receive(self.socket) {
    Ok(Some(Text(text))) => copy text
    Ok(Some(Bytes(_))) => "binary"
    Ok(None) => "eof"
    Err(TooLarge) => "too large"
    Err(Network) => "network"
    Err(error) => failure_name(error)
  }
}
`

export const observers = ['mount_observers', 'remove_container', 'resize', 'intersection', 'mutations',
  'Watch.poll', 'Watch.stop', 'poll_history', 'stop_history', 'pointer']
export const waits = ['Watch.wait', 'Watch.cancel', 'wait_history', 'Connection.next']
