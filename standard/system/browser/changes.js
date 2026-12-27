  let changes
  host.web_async_navigation_next_change = runtime.suspend(async () => {
    if (!globalThis.history) return unsupported
    if (!changes) {
      changes = inbox(1048576)
      let previous
      const changed = event => {
        if (event.type !== 'hashchange' || previous !== event.newURL) changes.push(locationFields())
        previous = event.type === 'popstate' ? location.href : undefined
      }
      for (const name of ['popstate', 'hashchange']) addEventListener(name, changed, { signal: lifetime.signal })
    }
    return changes.wait(active)
  }, -3)
