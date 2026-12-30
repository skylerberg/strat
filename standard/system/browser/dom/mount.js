  let mount
  function managedParent(state, node) {
    return node.parentNode ?? state.hosts.get(node)
  }
  function mountedNode(id) {
    if (!mount) throw closed
    const node = mount.nodes.get(id)
    for (let current = node; current; current = managedParent(mount, current)) {
      if (mount.trusted.has(current)) throw invalid
      if (current === mount.root) return node
    }
    throw invalid
  }
  function mountedElement(id) {
    const node = mountedNode(id)
    if (node.nodeType !== 1) throw invalid
    return node
  }
  function pendingElement(request, id) {
    const node = mountedElement(id)
    request.detachWith(onRemoval(node, request.close))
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
    for (const { detach } of listeners.values()) detach()
    for (const node of state.resources.keys()) releaseNode(state, node)
    queue.stop(closed)
    root.removeEventListener('submit', preventSubmission, true)
    root.replaceChildren()
    return 0
  }
  let submitting
  function preventSubmission(event) {
    if (submitting !== event.target) event.preventDefault()
  }
  lifetime.signal.addEventListener('abort', unmount)
  host.web_dom_unmount = unmount
  function mountRoot(bind) {
    const root = platform.root
    if (!globalThis.Element || !(root instanceof Element) || root.ownerDocument !== document) return unavailable
    if (root.closest('script, style, iframe, object, embed, template, title, textarea')) return invalid
    if (mount) return busy
    if (root.closest('form') || (!bind && root.childNodes.length)) return invalid
    const queue = inbox(1048576, { notify: platform.onEvents })
    const state = {
      root, queue, hosts: new WeakMap(), resources: new Map(), identities: new WeakMap([[root, 0]]), trusted: new WeakSet(),
      nodes: new Map([[0, root]]), listeners: new Map(), subscriptions: new Map(),
      drops: new WeakMap(), events: new WeakMap(), drag: new WeakMap(), clipboard: new WeakMap(), effects: new WeakMap()
    }
    bind?.(state)
    root.addEventListener('submit', preventSubmission, true)
    mount = state
    return 0
  }
  host.web_dom_mount = () => mountRoot()
