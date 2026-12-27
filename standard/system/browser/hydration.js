  function bindChildren(state, parent, reader) {
    const count = reader.number()
    if (count > 65536) throw tooLarge
    const nodes = new Map(), seen = new Set()
    for (let i = 0; i < count; i++) {
      const id = reader.number(), depth = reader.number()
      if (!depth || depth > 512 || state.nodes.has(id) || nodes.has(id)) throw invalid
      let node = parent
      for (let level = 0; level < depth; level++) {
        node = node.childNodes[reader.number()]
        if (!node || (node.nodeType !== 1 && node.nodeType !== 3)) throw invalid
        if (node.nodeType === 1) checkElement(node.localName, node instanceof HTMLElement ? null : node.namespaceURI, true, false)
      }
      if (seen.has(node) || (node.localName ?? '#text') !== reader.text()) throw invalid
      nodes.set(id, node)
      seen.add(node)
    }
    for (const [id, node] of nodes) {
      state.nodes.set(id, node)
      state.identities.set(node, id)
    }
  }
  host.web_edit_hydrate = operation(reader => mountRoot(state => bindChildren(state, state.root, reader)))
  host.web_edit_clone_template = operation(reader => {
    const name = reader.text(), parent = mountedNode(reader.number())
    if (!platform.templates || !Object.hasOwn(platform.templates, name)) return denied
    const template = platform.templates[name]
    if (!(template instanceof HTMLTemplateElement) || parent.nodeType === 3) return invalid
    const fragment = document.importNode(template.content, true)
    bindChildren(mount, fragment, reader)
    try { parent.appendChild(fragment) } catch { unmount(); return unavailable }
    return 0
  })
  host.web_edit_attach_shadow = operation(reader => {
    const host = mountedElement(reader.number()), id = reader.number()
    if (host === mount.root || host.shadowRoot || mount.nodes.has(id)) return invalid
    const shadow = host.attachShadow({ mode: 'open' })
    shadow.addEventListener('submit', preventSubmission, true)
    onRemoval(host, () => shadow.removeEventListener('submit', preventSubmission, true))
    mount.hosts.set(shadow, host)
    mount.nodes.set(id, shadow)
    mount.identities.set(shadow, id)
    return 0
  })
  host.web_edit_custom_element_defined = operation(reader =>
    globalThis.customElements ? [unsigned(+!!customElements.get(reader.text()))] : unsupported)
