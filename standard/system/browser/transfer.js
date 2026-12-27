  const effects = ['none', 'copy', 'move', 'link']
  let nextDrop = 1
  function transferDetail(state, node, event, parts) {
    const data = event.dataTransfer ?? event.clipboardData
    const kind = event.type
    const writable = kind === 'copy' || kind === 'cut' || kind === 'dragstart'
    if (writable) {
      const values = kind === 'dragstart' ? state.drag.get(node) : state.clipboard.get(node)
      if (values?.length) {
        if (kind !== 'dragstart') event.preventDefault()
        for (const [mime, value] of values) data.setData(mime, value)
      }
    }
    if ((kind === 'dragover' || kind === 'dragenter') && state.effects.has(node)) {
      data.dropEffect = state.effects.get(node)
    }
    const readable = kind === 'drop' || kind === 'paste'
    const types = Array.from(data.types)
    const values = ['text/plain', 'text/html', 'text/uri-list'].map(type => readable ? data.getData(type) : '')
    if (types.length > 256 || values.some(value => value.length > 1048576)) return false
    const effect = effects.indexOf(data.dropEffect)
    parts.push(unsigned(6), doubles(event.clientX ?? 0, event.clientY ?? 0), unsigned(effect < 0 ? 0 : effect),
      unsigned(types.length), ...types.flatMap(field), ...values.flatMap(field))
    if (readable) {
      const previous = state.drops.get(node)
      if (!previous || !state.events.has(event) || previous.ticket !== state.events.get(event)) {
        if (nextDrop > 0xffffffff || data.files.length > 256) return false
        const ticket = nextDrop++
        state.drops.set(node, { ticket, files: Array.from(data.files) })
        state.events.set(event, ticket)
      }
      const drop = state.drops.get(node)
      if (drop.files.length) {
        parts.push(unsigned(1), unsigned(1), unsigned(drop.ticket))
        return true
      }
    }
    parts.push(unsigned(0))
    return true
  }
