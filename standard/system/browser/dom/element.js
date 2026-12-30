  function elementIdentity(node) {
    const id = mount.identities.get(node)
    if (id === undefined || mountedElement(id) !== node) return [unsigned(0)]
    return [unsigned(1), unsigned(id)]
  }
  host.web_dom_active_element = () => {
    if (!mount) return closed
    try { return supply(active, elementIdentity(document.activeElement)) }
    catch (error) { return webError(error) }
  }
  host.web_dom_element_from_point = operation(reader => {
    if (!mount) return closed
    return elementIdentity(document.elementFromPoint(reader.double(), reader.double()))
  })
