  function locationFields(url = location) {
    const { origin, pathname, search, hash } = url
    return [origin, pathname, search, hash].flatMap(field)
  }
  host.web_navigation_current = () => globalThis.location ? supply(active, locationFields()) : unsupported
  function navigate(operation) {
    return (address, length) => {
      if (!globalThis.history) return unsupported
      try {
        const url = new URL(input(address, length).text(), location.href)
        if (url.origin !== location.origin || !['http:', 'https:'].includes(url.protocol)) return invalid
        history[operation](null, '', url)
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
