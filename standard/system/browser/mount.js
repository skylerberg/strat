  let mount
  function mountedElement(id) {
    if (!mount) throw closed
    const node = mount.nodes.get(id)
    if (node?.nodeType !== 1 || !mount.root.contains(node) || mount.trusted.has(node)) throw invalid
    return node
  }
  function onRemoval(node, release) {
    const { resources } = mount
    if (!resources.has(node)) resources.set(node, new Set())
    const pending = resources.get(node)
    pending.add(release)
    return () => {
      pending.delete(release)
      if (!pending.size) resources.delete(node)
    }
  }
  function releaseNode(state, node) {
    const releases = state.resources.get(node)
    if (!releases) return
    state.resources.delete(node)
    for (const release of releases) release()
  }
  function unmount() {
    if (!mount) return 0
    const state = mount
    const { root, listeners, queue } = state
    mount = undefined
    for (const detach of listeners.values()) detach()
    for (const node of state.resources.keys()) releaseNode(state, node)
    queue.stop(closed)
    root.removeEventListener('submit', preventSubmission, true)
    root.replaceChildren()
    return 0
  }
  function preventSubmission(event) { event.preventDefault() }
  lifetime.signal.addEventListener('abort', unmount)
  host.web_dom_unmount = unmount
  host.web_dom_mount = () => {
    const root = platform.root
    if (!globalThis.Element || !(root instanceof Element) || root.ownerDocument !== document) return unavailable
    if (root.closest('script, style, iframe, object, embed, template, title, textarea')) return invalid
    if (mount) return busy
    if (root.closest('form') || root.childNodes.length) return invalid
    const queue = inbox(1048576, () => {
      if (mount?.queue !== queue || !platform.onEvents) return
      if (active) setTimeout(() => { if (mount?.queue === queue) platform.onEvents() }, 0)
      else platform.onEvents()
    })
    root.addEventListener('submit', preventSubmission, true)
    mount = {
      root, queue, resources: new Map(), identities: new WeakMap([[root, 0]]), trusted: new WeakSet(),
      nodes: new Map([[0, root]]), listeners: new Map(), subscriptions: new Map(),
      drops: new WeakMap(), events: new WeakMap(), drag: new WeakMap(), clipboard: new WeakMap(), effects: new WeakMap()
    }
    return 0
  }
