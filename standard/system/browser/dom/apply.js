  const eventKinds = ['click', 'dblclick', 'input', 'change', 'submit', 'keydown', 'keyup',
    'focus', 'blur', 'pointerdown', 'pointerup', 'pointermove', 'resize', 'scroll',
    null, 'dragstart', 'drag', 'dragenter', 'dragleave', 'dragover', 'drop', 'dragend', 'paste', 'copy', 'cut',
    'pointercancel', 'touchstart', 'touchmove', 'touchend', 'touchcancel', 'mousemove', 'mousedown', 'mouseup']
  const namedEvent = eventKinds.indexOf(null)
  function subscribe(state, node, id, index, kind, prevent, stop, passive, capturing, once) {
    const target = kind === 'resize' ? window : node
    const registration = { detach, passive, rules: [] }
    function capture(event) {
      const modifiers = +event.shiftKey | event.ctrlKey << 1 | event.altKey << 2 | event.metaKey << 3
      if (prevent) event.preventDefault()
      for (const rule of registration.rules) {
        if (!rule.matches(event, modifiers)) continue
        if (rule.prevent) event.preventDefault()
        switch (rule.propagation) {
          case $$browserPropagation.Continue$$: break
          case $$browserPropagation.Stop$$: event.stopPropagation(); break
          case $$browserPropagation.StopImmediate$$: event.stopImmediatePropagation(); break
        }
      }
      if (stop) event.stopPropagation()
      const parts = [unsigned(id), unsigned(index)]
      if (index === namedEvent) parts.push(...field(kind))
      eventTarget(parts, state.identities, event.target)
      if (globalThis.CustomEvent && event instanceof CustomEvent) {
        parts.push(...customEventFields(event.detail))
      } else if (kind === 'beforeinput') {
        parts.push(unsigned(7), ...field(event.inputType ?? ''), unsigned(+(event.data != null)))
        if (event.data != null) parts.push(...field(event.data))
        parts.push(unsigned(+!!event.isComposing))
      } else if (kind === 'input' || kind === 'change') {
        const value = state.identities.has(event.target) ? event.target.value ?? '' : ''
        if (value.length > 1048576) return state.queue.stop(overflow)
        parts.push(unsigned(1), ...field(String(value)), unsigned(+!!event.target.checked), unsigned(+!!event.isComposing))
      } else if (kind === 'keydown' || kind === 'keyup') {
        parts.push(unsigned(2), ...field(event.key ?? ''), unsigned(modifiers), unsigned(+!!event.repeat), unsigned(+!!event.isComposing))
      } else if (pointerKind(kind)) {
        parts.push(unsigned(3), doubles(event.clientX ?? 0, event.clientY ?? 0), unsigned(modifiers), unsigned(event.buttons ?? 0), unsigned((event.pointerId ?? 0) >>> 0))
      } else if (kind === 'wheel') {
        parts.push(unsigned(4), doubles(event.deltaX, event.deltaY, event.deltaZ), unsigned(event.deltaMode), unsigned(modifiers))
      } else if (kind.startsWith('composition')) {
        parts.push(unsigned(5), ...field(event.data ?? ''))
      } else if (event.dataTransfer || event.clipboardData) {
        if (!transferDetail(state, node, event, parts)) return state.queue.stop(overflow)
      } else parts.push(unsigned(0))
      deliverEvent(state, event, parts, modifiers, capture)
    }
    target.addEventListener(kind, capture, { passive, capture: capturing, once })
    if (!state.subscriptions.has(node)) state.subscriptions.set(node, new Set())
    state.subscriptions.get(node).add(id)
    function detach() {
      target.removeEventListener(kind, capture, capturing)
      state.queue.remove(capture)
      state.listeners.delete(id)
      const ids = state.subscriptions.get(node)
      ids.delete(id)
      if (!ids.size) state.subscriptions.delete(node)
    }
    state.listeners.set(id, registration)
  }
  function prepare(state, reader, resources, unsafe, trace) {
    const { nodes, listeners, subscriptions, root } = state
    const created = new Map()
    const parents = new Map()
    const removed = new Set()
    const registrations = new Map()
    const operations = []
    function ancestors(node, visit) {
      let depth = 0
      for (; node && node !== root; node = parent(node)) {
        requireDom(++depth <= 512)
        visit(node)
      }
      return node
    }
    const parent = node => parents.has(node) ? parents.get(node) : managedParent(state, node)
    function lookup(id) {
      const node = created.get(id) ?? nodes.get(id)
      requireDom(node, 'unknown-node')
      const ancestor = ancestors(node, current => requireDom(!removed.has(current) && (unsafe || !state.trusted.has(current))))
      requireDom(ancestor === root || created.has(id))
      return node
    }
    function create(id, node) {
      requireDom(!nodes.has(id) && !created.has(id), 'duplicate-node')
      created.set(id, node)
      if (trace) trace.created.set(id, trace.current)
      if (unsafe) state.trusted.add(node)
      operations.push(() => nodes.set(id, node))
    }
    let index = 0
    while (!reader.done()) {
      if (trace) trace.current = { index }
      requireDom(index++ < 65536, 'command-limit')
      const command = reader.number()
      const id = reader.number()
      if (trace) {
        const location = trace.current
        location.command = domCommandNames[command]
        if (command === $$browserCommand.RemoveListener$$ || command === $$browserCommand.ListenerRules$$) location.listener = id
        else location.node = id
        trace.operations[operations.length] = location
      }
      if (command === $$browserCommand.Element$$) {
        const tag = reader.text()
        checkElement(tag, null, resources, unsafe)
        create(id, document.createElement(tag))
        continue
      }
      if (command === $$browserCommand.ElementNs$$) {
        const isMath = reader.flag(), tag = reader.text()
        const namespace = isMath ? math : svg
        checkElement(tag, namespace, resources, unsafe)
        create(id, document.createElementNS(namespace, tag))
        continue
      }
      if (command === $$browserCommand.Text$$) {
        create(id, document.createTextNode(reader.text()))
        continue
      }
      if (command === $$browserCommand.RemoveListener$$) {
        requireDom(registrations.get(id) ?? listeners.has(id))
        registrations.set(id, false)
        operations.push(() => listeners.get(id)?.detach())
        continue
      }
      if (command === $$browserCommand.ListenerRules$$) {
        const registration = registrations.get(id) ?? listeners.get(id)
        requireDom(registration)
        const rules = listenerRules(reader, registration.passive)
        operations.push(() => { listeners.get(id).rules = rules })
        continue
      }
      const node = lookup(id)
      if (command === $$browserCommand.Remove$$) {
        requireDom(node !== root && node.nodeType !== 11)
        removed.add(node)
        operations.push(() => {
          const stack = [node]
          while (stack.length) {
            const descendant = stack.pop()
            if (descendant.shadowRoot && state.hosts.has(descendant.shadowRoot)) stack.push(descendant.shadowRoot)
            for (const child of descendant.childNodes) stack.push(child)
            for (const key of subscriptions.get(descendant) ?? []) listeners.get(key).detach()
            state.queue.remove(descendant)
            releaseNode(state, descendant)
            state.drops.delete(descendant)
            state.drag.delete(descendant)
            state.clipboard.delete(descendant)
            state.effects.delete(descendant)
            nodes.delete(state.identities.get(descendant))
            state.identities.delete(descendant)
          }
          node.remove()
        })
        continue
      }
      if (command === $$browserCommand.SetText$$) {
        const text = reader.text()
        requireDom(node.nodeType === 3, 'expected-text-node')
        operations.push(() => { node.data = text })
        continue
      }
      requireDom(node.nodeType === 1 || (node.nodeType === 11 && (command === $$browserCommand.Append$$ || command === $$browserCommand.InsertBefore$$)))
      if (command === $$browserCommand.Append$$ || command === $$browserCommand.InsertBefore$$) {
        const child = lookup(reader.number())
        requireDom(child !== root && child.nodeType !== 11)
        const reference = command === $$browserCommand.InsertBefore$$ ? lookup(reader.number()) : null
        requireDom(!reference || parent(reference) === node)
        ancestors(node, ancestor => requireDom(ancestor !== child))
        parents.set(child, node)
        operations.push(() => node.insertBefore(child, reference))
        continue
      }
      if (command === $$browserCommand.AddListener$$) {
        const listener = reader.number(), index = reader.number()
        const kind = index === namedEvent ? reader.text() : eventKinds[index]
        const prevent = reader.flag(), stop = reader.flag(), passive = reader.flag()
        const capturing = reader.flag(), once = reader.flag()
        if (trace) trace.current.listener = listener
        requireDom(!(registrations.get(listener) ?? listeners.has(listener)), 'duplicate-listener')
        requireDom(kind, 'unknown-event')
        requireDom(kind !== 'resize' || node === root, 'resize-requires-root')
        requireDom(!(prevent && passive), 'passive-prevention')
        registrations.set(listener, { passive })
        operations.push(() => subscribe(state, node, listener, index, kind, prevent, stop, passive, capturing, once))
        continue
      }
      requireDom(node !== root || command === $$browserCommand.AppendHtml$$ && unsafe)
      switch (command) {
        case $$browserCommand.Attribute$$:
        case $$browserCommand.RemoveAttribute$$:
        case $$browserCommand.AttributeNs$$:
        case $$browserCommand.RemoveAttributeNs$$: {
          const namespaced = command === $$browserCommand.AttributeNs$$ || command === $$browserCommand.RemoveAttributeNs$$
          const namespace = namespaced ? reader.text() : null
          const name = reader.text()
          const remove = command === $$browserCommand.RemoveAttribute$$ || command === $$browserCommand.RemoveAttributeNs$$
          if (namespaced) document.createAttributeNS(namespace, name)
          else document.createAttribute(name)
          const value = attribute(node, name, remove ? undefined : reader.text(), resources, unsafe)
          operations.push(() => {
            if (namespaced) {
              if (remove) node.removeAttributeNS(namespace, name.split(':').pop())
              else node.setAttributeNS(namespace, name, value)
            } else if (remove) node.removeAttribute(name)
            else node.setAttribute(name, value)
            if (!unsafe) protectLink(node)
          })
          break
        }
        case $$browserCommand.Value$$: {
          const value = reader.text()
          requireDom(['INPUT', 'TEXTAREA', 'SELECT', 'OPTION'].includes(node.tagName))
          operations.push(() => { if (node.value !== value) node.value = value })
          break
        }
        case $$browserCommand.Toggle$$: {
          const property = ['checked', 'disabled', 'selected', 'hidden'][reader.number()]
          const enabled = reader.flag()
          requireDom(property && property in node)
          operations.push(() => { node[property] = enabled })
          break
        }
        case $$browserCommand.Class$$: {
          const name = reader.text(), enabled = reader.flag()
          requireDom(name && !/\s/.test(name))
          operations.push(() => node.classList.toggle(name, enabled))
          break
        }
        case $$browserCommand.Focus$$: operations.push(() => node.focus()); break
        case $$browserCommand.Blur$$: operations.push(() => node.blur()); break
        case $$browserCommand.ScrollIntoView$$: operations.push(() => node.scrollIntoView()); break
        case $$browserCommand.SetStyle$$:
        case $$browserCommand.RemoveStyle$$: {
          const property = reader.text()
          requireDom(property && node.style)
          if (command === $$browserCommand.RemoveStyle$$) operations.push(() => node.style.removeProperty(property))
          else {
            const value = reader.text(), important = reader.flag()
            requireDom(CSS.supports(property, value) && (resources || localStyle(value)))
            operations.push(() => node.style.setProperty(property, value, important ? 'important' : ''))
          }
          break
        }
        case $$browserCommand.AppendHtml$$: {
          requireDom(unsafe)
          const markup = reader.text()
          operations.push(() => node.insertAdjacentHTML('beforeend', markup))
          break
        }
        case $$browserCommand.ShowDialog$$: {
          requireDom(node instanceof HTMLDialogElement)
          const modal = reader.flag()
          operations.push(() => modal ? node.showModal() : node.show())
          break
        }
        case $$browserCommand.CloseDialog$$: {
          requireDom(node instanceof HTMLDialogElement)
          const value = reader.text()
          operations.push(() => node.close(value))
          break
        }
        case $$browserCommand.SetSelection$$: {
          const start = reader.number(), end = reader.number()
          requireDom(node instanceof HTMLTextAreaElement || node instanceof HTMLInputElement)
          operations.push(() => node.setSelectionRange(start, end))
          break
        }
        case $$browserCommand.CapturePointer$$: {
          const pointer = reader.number(), acquire = reader.flag()
          operations.push(() => {
            if (acquire) node.setPointerCapture(pointer)
            else node.releasePointerCapture(pointer)
          })
          break
        }
        case $$browserCommand.DragData$$:
        case $$browserCommand.ClipboardData$$: {
          const entries = []
          const count = reader.number()
          requireDom(count <= 256)
          for (let i = 0; i < count; i++) entries.push([reader.text(), reader.text()])
          const table = command === $$browserCommand.DragData$$ ? state.drag : state.clipboard
          operations.push(() => table.set(node, entries))
          break
        }
        case $$browserCommand.DispatchCustom$$: {
          const name = reader.text(), detail = customEventDetail(reader)
          requireDom(name && name.length <= 256)
          const event = new CustomEvent(name, {
            detail, bubbles: reader.flag(), cancelable: reader.flag(), composed: reader.flag()
          })
          operations.push(() => node.dispatchEvent(event))
          break
        }
        case $$browserCommand.DropEffect$$: {
          const effect = effects[reader.number()]
          requireDom(effect)
          operations.push(() => state.effects.set(node, effect))
          break
        }
        default: requireDom(false)
      }
    }
    for (const [id, node] of created) {
      if (trace) trace.current = trace.created.get(id)
      if (!removed.has(node)) requireDom(parent(node), 'unattached-node')
      state.identities.set(node, id)
    }
    return operations
  }
  function applyBatch(address, length, resources, unsafe) {
    const report = platform.onDomError
    const trace = report && { operations: [], created: new Map() }
    function fail(status, phase, reason) {
      if (trace) {
        const error = { phase, reason, ...trace.current }
        queueMicrotask(() => report(error))
      }
      return status
    }
    if (!mount) return fail(closed, 'validation', 'not-mounted')
    if (Number(length) > 8388608) return fail(tooLarge, 'validation', 'batch-limit')
    let operations
    try {
      operations = prepare(mount, input(address, length), resources, unsafe, trace)
    } catch (error) {
      return fail(invalid, 'validation', error instanceof DomValidationError ? error.message : 'invalid-command')
    }
    try {
      for (let index = 0; index < operations.length; index++) {
        if (trace) trace.current = trace.operations[index]
        operations[index]()
      }
      return 0
    } catch {
      unmount()
      return fail(unavailable, 'mutation', 'mutation-failed')
    }
  }
  host.web_dom_apply = (address, length) => applyBatch(address, length, false, false)
  host.web_dom_apply_resources = (address, length) => applyBatch(address, length, true, false)
  host.web_dom_apply_unsafe = (address, length) => applyBatch(address, length, true, true)
