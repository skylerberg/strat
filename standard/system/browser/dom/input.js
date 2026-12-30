  const modifierNames = ['Alt', 'AltGraph', 'CapsLock', 'Control', 'Fn', 'FnLock', 'Hyper', 'Meta',
    'NumLock', 'ScrollLock', 'Shift', 'Super', 'Symbol', 'SymbolLock']
  function pointerKind(kind) {
    return kind === 'click' || kind === 'dblclick' || kind === 'contextmenu' || kind === 'auxclick' ||
      kind.startsWith('pointer') || kind.startsWith('mouse') || kind.endsWith('pointercapture')
  }
  function signedInput(value) {
    return unsigned(value < 0 ? -2 * value - 1 : 2 * value)
  }
  function eventTarget(parts, identities, node) {
    const target = identities.get(node)
    parts.push(unsigned(+(target !== undefined)))
    if (target !== undefined) parts.push(unsigned(target))
  }
  function touchList(parts, identities, touches) {
    if (touches.length > 256) return false
    parts.push(unsigned(touches.length))
    for (const touch of touches) {
      parts.push(signedInput(touch.identifier))
      eventTarget(parts, identities, touch.target)
      parts.push(doubles(touch.screenX, touch.screenY, touch.clientX, touch.clientY, touch.pageX, touch.pageY,
        touch.radiusX, touch.radiusY, touch.rotationAngle, touch.force, touch.altitudeAngle ?? 0, touch.azimuthAngle ?? 0),
        ...field(touch.touchType ?? ''))
    }
    return true
  }
  function pointerSample(event) {
    const sample = doubles(event.timeStamp, event.clientX ?? 0, event.clientY ?? 0, event.movementX ?? 0, event.movementY ?? 0,
      event.pressure ?? 0, event.tangentialPressure ?? 0, event.width ?? 1, event.height ?? 1, event.tiltX ?? 0,
      event.tiltY ?? 0, event.twist ?? 0, event.altitudeAngle ?? Math.PI / 2, event.azimuthAngle ?? 0)
    return [sample, signedInput(event.button ?? 0), unsigned(event.buttons ?? 0)]
  }
  function deliverEvent(state, event, parts, modifiers, owner) {
    parts.push(doubles(event.timeStamp), Uint8Array.of(event.cancelable, event.defaultPrevented, event.bubbles,
      event.composed, event.isTrusted, event.eventPhase))
    eventTarget(parts, state.identities, event.currentTarget)
    eventTarget(parts, state.identities, event.relatedTarget)
    const names = event.getModifierState ? modifierNames.filter(name => event.getModifierState(name)) : []
    parts.push(unsigned(names.length), ...names.flatMap(field))
    if (event.type === 'keydown' || event.type === 'keyup') {
      parts.push(unsigned(1), ...field(event.code ?? ''), unsigned(event.location ?? 0))
    } else if (pointerKind(event.type)) {
      const coalesced = event.getCoalescedEvents?.() ?? []
      const predictions = event.getPredictedEvents?.() ?? []
      if (coalesced.length + predictions.length > 8192) return state.queue.stop(overflow)
      parts.push(unsigned(2), signedInput(event.button ?? 0), ...field(event.pointerType ?? ''), unsigned(+!!event.isPrimary),
        doubles(event.screenX ?? 0, event.screenY ?? 0, event.pageX ?? 0, event.pageY ?? 0, event.offsetX ?? 0, event.offsetY ?? 0))
      if (event.persistentDeviceId === undefined) parts.push(unsigned(0))
      else parts.push(unsigned(1), signedInput(event.persistentDeviceId))
      parts.push(unsigned(predictions.length))
      for (const prediction of predictions) parts.push(...pointerSample(prediction))
      const samples = coalesced.length ? coalesced : [event]
      const moving = event.type === 'pointermove' || event.type === 'mousemove'
      const append = previous => {
        const x = (previous?.x ?? 0) + (event.movementX ?? 0)
        const y = (previous?.y ?? 0) + (event.movementY ?? 0)
        const chunks = previous?.chunks ?? []
        const count = (previous?.count ?? 0) + samples.length
        let size = previous?.size ?? 0
        for (const sample of samples) {
          for (const bytes of pointerSample(sample)) {
            size += bytes.length
            chunks.push(bytes)
          }
        }
        parts.push(doubles(x, y), unsigned(count))
        return { x, y, count, chunks, size }
      }
      return state.queue.push(parts, owner, moving, event.target, event.pointerId, append)
    } else if (event.touches && event.targetTouches && event.changedTouches) {
      parts.push(unsigned(3))
      for (const touches of [event.touches, event.targetTouches, event.changedTouches]) {
        if (!touchList(parts, state.identities, touches)) return state.queue.stop(overflow)
      }
      parts.push(unsigned(modifiers))
    } else parts.push(unsigned(0))
    state.queue.push(parts, owner, event.type === 'resize' || event.type === 'scroll', event.target)
  }
  function inputCondition(reader) {
    const kind = reader.number()
    if (kind === $$browserInputCondition.Modifier$$) {
      const name = reader.text()
      return event => event.getModifierState?.(name)
    }
    let property
    switch (kind) {
      case $$browserInputCondition.Key$$: property = 'key'; break
      case $$browserInputCondition.Code$$: property = 'code'; break
      case $$browserInputCondition.Button$$: property = 'button'; break
      case $$browserInputCondition.Buttons$$: property = 'buttons'; break
      default: throw invalid
    }
    const value = property === 'key' || property === 'code' ? reader.text() : reader.number()
    const modifiers = reader.number()
    requireDom(modifiers <= 15)
    return (event, mask) => mask === modifiers && event[property] === value
  }
  function listenerRules(reader, passive) {
    const count = reader.number()
    requireDom(count <= 256)
    return Array.from({ length: count }, () => {
      const matches = inputCondition(reader), prevent = reader.flag(), propagation = reader.number()
      requireDom(!(prevent && passive))
      return { matches, prevent, propagation }
    })
  }
