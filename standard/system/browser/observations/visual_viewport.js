  host.web_dom_watch_visual_viewport = () => {
    const viewport = globalThis.visualViewport
    if (!viewport) return unsupported
    return supply(active, subscribeTo(queue => {
      const controller = new AbortController()
      for (const [index, name] of ['resize', 'scroll', 'scrollend'].entries()) {
        viewport.addEventListener(name, () => {
          queue.push([unsigned(8), unsigned(index), visualViewportFields(viewport)], name, name !== 'scrollend')
        }, { signal: controller.signal })
      }
      return () => controller.abort()
    }))
  }
