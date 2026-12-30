  function lockedElement() {
    let node = document.pointerLockElement
    while (node?.shadowRoot?.pointerLockElement) node = node.shadowRoot.pointerLockElement
    return node
  }
  host.web_dom_pointer_lock_element = () => {
    if (!globalThis.document || !('pointerLockElement' in document)) return unsupported
    if (!mount) return closed
    const id = mount.identities.get(lockedElement())
    return supply(active, id === undefined ? [unsigned(0)] : [unsigned(1), unsigned(id)])
  }
