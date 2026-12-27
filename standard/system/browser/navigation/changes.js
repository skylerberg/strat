  let changes
  function navigationChanges() {
    if (changes) return changes
    const controller = new AbortController()
    const queue = inbox(1048576, { notify: platform.onEvents, detach: () => controller.abort() })
    let previous
    const changed = event => {
      if (event.type === 'popstate') {
        previous = location.href
        queue.push(locationFields())
      } else {
        const href = event.newURL || location.href
        if (previous !== href) {
          let url
          try { url = new URL(href) } catch { return }
          if (url.origin === location.origin) queue.push(locationFields(url))
        }
        previous = undefined
      }
    }
    for (const name of ['popstate', 'hashchange']) addEventListener(name, changed, { signal: controller.signal })
    changes = queue
    return queue
  }
  function stopChanges() {
    changes?.stop(closed)
    changes = undefined
    return 0
  }
  host.web_navigation_stop_changes = stopChanges
  lifetime.signal.addEventListener('abort', stopChanges)
  host.web_navigation_try_next_change = () => globalThis.history ? navigationChanges().poll(active) : unsupported
