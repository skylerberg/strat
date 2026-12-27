  host.web_dom_observe_mutations = operation(reader => {
    if (!globalThis.MutationObserver) return unsupported
    const node = mountedElement(reader.number())
    const options = { childList: reader.flag(), attributes: reader.flag(), characterData: reader.flag(), subtree: reader.flag() }
    if (!options.childList && !options.attributes && !options.characterData) return invalid
    const state = mount
    return observe(node, null, queue => new MutationObserver(records => {
      const parts = [unsigned(2)]
      let count = 0
      for (const record of records) {
        const target = state.identities.get(record.target)
        if (target === undefined || state.nodes.get(target) !== record.target || state.trusted.has(record.target)) continue
        if (++count > 256) return queue.stop(overflow)
        switch (record.type) {
          case 'childList':
            parts.push(unsigned(0), unsigned(target), unsigned(record.addedNodes.length), unsigned(record.removedNodes.length))
            break
          case 'attributes':
            parts.push(unsigned(1), unsigned(target), ...field(record.attributeName), unsigned(+!!record.attributeNamespace))
            if (record.attributeNamespace) parts.push(...field(record.attributeNamespace))
            break
          case 'characterData':
            parts.push(unsigned(2), unsigned(target))
            break
        }
      }
      if (count) {
        parts.splice(1, 0, unsigned(count))
        queue.push(parts)
      }
    }), options)
  })
