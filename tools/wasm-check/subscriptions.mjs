export const subscriptions = `
val container: browser.NodeId = browser.NodeId(101)
val observed: browser.NodeId = browser.NodeId(102)
val sibling: browser.NodeId = browser.NodeId(103)

public fun mount_observers() -> Bool can browser.mount, browser.apply {
  if browser.mount() is Err(_) { return false }
  var batch = browser.Batch.new()
  element(ref batch, browser.root, container, "div")
  element(ref batch, container, observed, "div")
  element(ref batch, browser.root, sibling, "div")
  batch.push(browser.Command.SetStyle(id: observed, property: "width", value: "64px", important: false))
  batch.push(browser.Command.SetStyle(id: observed, property: "height", value: "32px", important: false))
  listen(ref batch, browser.root, browser.EventKind.PointerMove)
  batch.push(browser.Command.AddListener(node: browser.root, listener: browser.ListenerId(1), kind: browser.EventKind.Click, flags: browser.listen))
  browser.apply(batch).is_ok()
}

public fun remove_container() -> Bool can browser.apply {
  var batch = browser.Batch.new()
  batch.push(browser.Command.Remove(id: container))
  browser.apply(batch).is_ok()
}

public fun pointer() -> String can browser.try_next_event {
  val Ok(Some(event)) = browser.try_next_event() else { return "" }
  val Some(node) = event.target else { return "" }
  if event.kind is Click { return "click" }
  if event.detail is Pointer(pointer_id, ..) { return "\${node.value}/\${pointer_id}" }
  ""
}

public opaque type Watch(subscription: browser.Subscription)

public fun hit_test() -> Bool can browser.active_element, browser.element_from_point, browser.measure, browser.apply {
  var batch = browser.Batch.new()
  batch.push(browser.Command.Attribute(id: observed, name: "tabindex", value: "0"))
  batch.push(browser.Command.Focus(id: observed))
  val Ok(rect) = browser.measure(observed) else {return false}
  browser.apply(batch).is_ok() && browser.active_element() == Ok(Some(observed)) &&
    browser.element_from_point(rect.x + 1, rect.y + 1) == Ok(Some(observed)) &&
    browser.element_from_point(-1, -1) == Ok(None)
}

public fun custom_event() -> Bool can browser.apply, browser.try_next_event {
  var batch = browser.Batch.new()
  batch.push(browser.Command.AddListener(node: container, listener: browser.ListenerId(800),
    kind: browser.EventKind.Named("painted"), flags: browser.listen))
  batch.push(browser.Command.DispatchCustom(id: observed, name: "painted",
    detail: browser.CustomDetail.Bytes([0, 255]), bubbles: true, cancelable: true, composed: false))
  if browser.apply(batch) is Err(_) {return false}
  val Ok(Some(event)) = browser.try_next_event() else {return false}
  event.target == Some(observed) && event.detail is Custom(Bytes(bytes)) && bytes == [0, 255]
}

public fun invalid_custom() -> Bool can browser.apply {
  var batch = browser.Batch.new()
  batch.push(browser.Command.DispatchCustom(id: observed, name: "painted",
    detail: browser.CustomDetail.Json("{"), bubbles: true, cancelable: true, composed: false))
  browser.apply(batch) is Err(Invalid)
}

public fun custom_json() -> String can browser.try_next_event {
  val Ok(Some(event)) = browser.try_next_event() else {return ""}
  if event.detail is Custom(Json(value)) {copy(value)} else {""}
}

public fun visual_size() -> Bool can browser.visual_viewport {
  browser.visual_viewport() is Ok(size) && size.width > 0 && size.height > 0 && size.scale > 0
}
public fun viewport_events() -> Watch can browser.watch_visual_viewport, panic {
  Watch(browser.watch_visual_viewport().expect("visual viewport"))
}
public fun media_events() -> Watch can browser.watch_media, panic {
  Watch(browser.watch_media("(min-width: 1px)").expect("media"))
}
public fun gamepad_events() -> Watch can browser.watch_gamepads, panic {
  Watch(browser.watch_gamepads().expect("gamepads"))
}
public fun haptics() -> Bool can browser.gamepad_effects, browser.play_gamepad_effect, browser.reset_gamepad {
  val params = browser.Rumble(effect: browser.GamepadEffect.DualRumble, duration_ms: 42, delay_ms: 0,
    strong: 0.5, weak: 0.25, left_trigger: 0, right_trigger: 0)
  browser.gamepad_effects(1) == Ok([browser.GamepadEffect.DualRumble]) &&
    browser.play_gamepad_effect(1, params) is Ok(Complete) &&
    browser.play_gamepad_effect(1, params with (weak: 2)) is Err(Invalid) &&
    browser.play_gamepad_effect(0, params) is Err(Unavailable) && browser.reset_gamepad(1) is Ok(Preempted)
}

public fun resize() -> Watch can browser.observe_resize, panic {
  Watch(browser.observe_resize(observed, browser.ResizeBox.Content).expect("resize"))
}

public fun intersection() -> Watch can browser.observe_intersection, panic {
  Watch(browser.observe_intersection(observed, browser.viewport_intersection).expect("intersection"))
}

public fun mutations(other: Bool) -> Watch can browser.observe_mutations, panic {
  val options = browser.MutationOptions(children: true, attributes: true, text: true, subtree: true)
  Watch(browser.observe_mutations(if other { sibling } else { observed }, options).expect("mutations"))
}

fun describe(change: browser.Observation) -> String {
  match change {
    Resized(node, content, sizes) => {
      if node == observed && sizes.first() is Some(size) && size.inline_size == content.width && content.height == 32.0 {
        if content.width == 64.0 { "initial" } else if content.width == 96.0 { "resized" } else { "intermediate" }
      } else { "unexpected size" }
    }
    Intersection(node, intersecting, ratio, bounds, root_bounds, ..) => {
      if node == observed && intersecting && ratio > 0.0 && bounds.height == 32.0 && root_bounds is Some(_) { "visible" } else { "hidden" }
    }
    Page(event) => copy(event.name)
    GpuError(message, ..) => copy(message)
    ViewportChanged(event, viewport) => {
      if viewport.scale <= 0 { return "invalid scale" }
      match event {
        Resize => "resize"
        Scroll => "scroll"
        ScrollEnd => "end"
      }
    }
    MediaChanged(media, matches) => if matches {copy(media)} else {"unmatched"}
    GamepadChanged(connected, gamepad, timestamp_ms) => {
      if gamepad.index != 1 || timestamp_ms != 42 || gamepad.axes.first() != Some(0.5) { return "invalid gamepad" }
      if connected {copy(gamepad.id)} else {"disconnected"}
    }
    Position(_) | Sensor(_) => "sensor"
    Performance(_) => "timing"
    Usb(connected: _, descriptor: _) => "usb"
    Mutations(records) => {
      var names = ""
      for record in records {
        if record is Attribute(target, name, ..) { names.push("\${target.value}/\${name} ") }
      }
      move names
    }
  }
}

fun failure_name(error: browser.Error) -> String {
  match error {
    Closed => "closed"
    Busy => "busy"
    Overflow => "overflow"
    _ => "failure"
  }
}

public fun Watch.poll(self) -> String can browser.try_next_observation {
  match browser.try_next_observation(self.subscription) {
    Ok(Some(change)) => describe(change)
    Ok(None) => ""
    Err(error) => failure_name(error)
  }
}

public fun Watch.wait(self) -> String can browser.next_observation {
  match browser.next_observation(self.subscription) {
    Ok(change) => describe(change)
    Err(error) => failure_name(error)
  }
}

public fun Watch.cancel(self) -> Bool can browser.next_observation, tasks.Run, panic {
  concurrent {
    {
      if !(browser.next_observation(self.subscription) is Err(Cancelled)) { panic("expected cancelled wait") }
    }
    return true
  }
  false
}

public fun Watch.stop(self) -> Bool can browser.unsubscribe { browser.unsubscribe(self.subscription).is_ok() }

public fun poll_history() -> String can browser.try_next_change {
  match browser.try_next_change() {
    Ok(Some(page)) => copy(page.hash)
    Ok(None) => ""
    Err(error) => failure_name(error)
  }
}

public fun stop_history() -> Bool can browser.stop_changes { browser.stop_changes().is_ok() }
public fun wait_history() -> Bool can browser.next_change { browser.next_change() is Err(Closed) }

public fun Connection.next(self) -> String can browser.receive {
  match browser.receive(self.socket) {
    Ok(Some(Text(text))) => copy(text)
    Ok(Some(Bytes(_))) => "binary"
    Ok(None) => "eof"
    Err(TooLarge) => "too large"
    Err(Network) => "network"
    Err(error) => failure_name(error)
  }
}
`

export const observers = ['hit_test', 'custom_event', 'custom_json', 'invalid_custom', 'visual_size', 'viewport_events', 'media_events', 'gamepad_events',
  'mount_observers', 'remove_container', 'resize', 'intersection', 'mutations',
  'Watch.poll', 'Watch.stop', 'poll_history', 'stop_history', 'pointer']
export const waits = ['haptics', 'Watch.wait', 'Watch.cancel', 'wait_history', 'Connection.next']
