  let mount
  function unmount() {
    if (!mount) return 0
    const { root, listeners, queue } = mount
    mount = undefined
    for (const detach of listeners.values()) detach()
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
    mount = { root, queue, identities: new WeakMap([[root, 0]]), trusted: new WeakSet(), nodes: new Map([[0, root]]), listeners: new Map(), subscriptions: new Map() }
    return 0
  }
