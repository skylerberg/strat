  function locationFields(url = location) {
    const { origin, pathname, search, hash } = url
    return [origin, pathname, search, hash].flatMap(field)
  }
  host.web_navigation_current = () => globalThis.location ? supply(active, locationFields()) : unsupported
  function navigate(operation, withState = false) {
    return (address, length, payload, size) => {
      if (!globalThis.history) return unsupported
      try {
        const reader = input(address, length)
        const url = new URL(reader.text(), location.href)
        const state = withState ? view(payload, size) : null
        if (state && state.length > 1048576) return -2
        if (url.origin !== location.origin || !['http:', 'https:'].includes(url.protocol)) return invalid
        history[operation](state?.slice() ?? null, '', url)
        return 0
      } catch { return invalid }
    }
  }
  host.web_navigation_push = navigate('pushState')
  host.web_navigation_replace = navigate('replaceState')
  function traverse(delta) {
    if (!globalThis.history) return unsupported
    try { history.go(delta); return 0 } catch { return unavailable }
  }
  host.web_navigation_back = () => traverse(-1)
  host.web_navigation_forward = () => traverse(1)
  host.web_forms_push_state = navigate('pushState', true)
  host.web_forms_replace_state = navigate('replaceState', true)
