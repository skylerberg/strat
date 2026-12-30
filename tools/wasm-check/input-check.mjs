export async function checkInput(api, root, check) {
  check(await api.mount_input(), 'mount input')
  const canvas = root.firstChild
  function shortcut(ctrlKey) {
    return canvas.dispatchEvent(new KeyboardEvent('keydown', { code: 'KeyA', key: 'q', location: 1, ctrlKey, cancelable: true }))
  }
  let keyCount = 0
  canvas.addEventListener('keydown', () => keyCount++)
  check(!shortcut(true) && keyCount === 0 && await api.input_key(), 'cancel a shortcut by physical code and modifiers')
  check(shortcut(false) && keyCount === 1 && !(await api.input_key()), 'leave an unmodified key alone')
  let bubbled = false
  const parent = () => { bubbled = true }
  root.addEventListener('mousedown', parent)
  const right = new MouseEvent('mousedown', { button: 2, buttons: 3, bubbles: true, cancelable: true })
  check(!canvas.dispatchEvent(right) && !bubbled && await api.input_button(), 'stop only the right click at its target')
  root.removeEventListener('mousedown', parent)
  canvas.hasPointerCapture = id => id === 9
  check(await api.captured(), 'read capture for a particular pointer')
  function pen(clientX, movementX, movementY) {
    return new PointerEvent('pointermove', { pointerId: 1, pointerType: 'pen', button: -1,
      clientX, movementX, movementY, pressure: 0.5, tiltX: -20 })
  }
  const stroke = pen(11, 1, -1)
  Object.defineProperty(stroke, 'getCoalescedEvents', { value: () => [pen(10, 0, 0), pen(11, 1, -1)] })
  canvas.dispatchEvent(stroke)
  const end = pen(15, 4, -3)
  Object.defineProperty(end, 'getPredictedEvents', { value: () => [pen(20, 5, 0)] })
  Object.defineProperty(end, 'persistentDeviceId', { value: 27 })
  canvas.dispatchEvent(end)
  check(await api.input_samples(), 'sum adjacent movement and preserve ordered pen samples')
  const points = [{ identifier: -7, target: canvas, force: 0.5, clientX: 2, clientY: 3,
    screenX: 2, screenY: 3, pageX: 2, pageY: 3, radiusX: 1, radiusY: 1, rotationAngle: 0 }]
  canvas.dispatchEvent(Object.assign(new Event('touchstart'), {
    touches: points, targetTouches: points, changedTouches: points,
  }))
  check(await api.input_touch(), 'touch lists and mounted touch target')
  let locked = null
  Object.defineProperty(document, 'pointerLockElement', { configurable: true, get: () => locked })
  Object.defineProperty(document, 'exitPointerLock', { configurable: true, value() {
    locked = null
    document.dispatchEvent(new Event('pointerlockchange'))
  } })
  try {
    canvas.requestPointerLock = async options => {
      check(options.unadjustedMovement, 'request raw mouse motion')
      locked = canvas
    }
    check(await api.lock_input(true) && await api.input_locked(), 'lock mounted canvas')
    check(await api.lock_input(false) && !(await api.input_locked()), 'release pointer lock')
    locked = document.body
    check(!(await api.lock_input(false)) && locked === document.body, 'leave external pointer lock intact')
    locked = null
    canvas.requestPointerLock = () => {
      queueMicrotask(() => {
        locked = canvas
        document.dispatchEvent(new Event('pointerlockchange'))
      })
    }
    check(await api.lock_input(true) && await api.input_locked(), 'wait for event-only pointer lock')
    await api.stop()
    check(!locked, 'unmount releases pointer lock')
  } finally {
    delete document.pointerLockElement
    delete document.exitPointerLock
  }
}
