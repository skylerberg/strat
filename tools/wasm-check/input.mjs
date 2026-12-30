export const inputSource = `
public fun mount_input() -> Bool can browser.Dom {
  if browser.mount() is Err(_) { return false }
  var batch = browser.Batch.new()
  val node = browser.NodeId(710)
  element(ref batch, browser.root, node, "canvas")
  val listener = browser.ListenerId(711)
  batch.push(browser.Command.AddListener(node, listener, kind: browser.EventKind.KeyDown, flags: browser.listen))
  val condition = browser.InputCondition.Code(code: "KeyA", modifiers: 2)
  val rule = browser.EventRule(move condition, prevent_default: true, propagation: browser.Propagation.StopImmediate)
  batch.push(browser.Command.ListenerRules(listener, rules: [move rule]))
  batch.push(browser.Command.AddListener(node, listener: browser.ListenerId(712), kind: browser.EventKind.PointerMove, flags: browser.listen))
  batch.push(browser.Command.AddListener(node, listener: browser.ListenerId(713), kind: browser.EventKind.TouchStart, flags: browser.listen))
  batch.push(browser.Command.AddListener(node, listener: browser.ListenerId(714), kind: browser.EventKind.MouseDown, flags: browser.listen))
  val right = browser.InputCondition.Button(button: 2, modifiers: 0)
  batch.push(browser.Command.ListenerRules(listener: browser.ListenerId(714), rules: [
    browser.EventRule(condition: move right, prevent_default: true, propagation: browser.Propagation.Stop),
  ]))
  browser.apply(batch).is_ok()
}

public fun input_key() -> Bool can browser.try_next_event {
  if browser.try_next_event() is Ok(Some(event)) && event.input is Keyboard(code, location) {
    return code == "KeyA" && location == 1 && event.modifier_states.contains("Control") && event.cancelable && event.default_prevented
  }
  false
}

public fun input_button() -> Bool can browser.try_next_event {
  if browser.try_next_event() is Ok(Some(event)) && event.input is Pointer(button, ..) &&
      event.detail is Pointer(buttons, ..) {
    return button == 2 && buttons == 3 && event.default_prevented && event.current_target == Some(browser.NodeId(710))
  }
  false
}

public fun input_samples() -> Bool can browser.try_next_event {
  if browser.try_next_event() is Ok(Some(event)) &&
      event.input is Pointer(button, pointer_type, device_id, movement_x, movement_y, samples, predictions, ..) &&
      samples.first() is Some(start) && samples.last() is Some(end) && predictions.first() is Some(next) {
    return button == -1 && pointer_type == "pen" && movement_x == 5.0 && movement_y == -4.0 &&
      device_id == Some(27) && predictions.length() == 1 && next.x == 20 &&
      samples.length() == 3 && start.x == 10.0 && start.pressure == 0.5 && end.x == 15.0 && end.tilt_x == -20.0
  }
  false
}

public fun input_touch() -> Bool can browser.try_next_event {
  if browser.try_next_event() is Ok(Some(event)) && event.input is Touches(touches, target_touches, changed_touches, ..) &&
      touches.first() is Some(point) {
    return target_touches.length() == 1 && changed_touches.length() == 1 &&
      point.identifier == -7 && point.target == Some(browser.NodeId(710)) && point.force == 0.5
  }
  false
}

public fun captured() -> Bool can browser.has_pointer_capture {
  browser.has_pointer_capture(browser.NodeId(710), 9) == Ok(true)
}

public fun lock_input(acquire: Bool) -> Bool can browser.pointer_lock {
  browser.pointer_lock(if acquire { Some(browser.NodeId(710)) } else { None }, unadjusted: true).is_ok()
}

public fun input_locked() -> Bool can browser.pointer_lock_element {
  browser.pointer_lock_element() == Ok(Some(browser.NodeId(710)))
}
`

export const inputExports = ['mount_input', 'input_button', 'captured', 'input_key', 'input_samples', 'input_touch', 'lock_input', 'input_locked']
