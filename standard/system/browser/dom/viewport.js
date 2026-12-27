  host.web_dom_viewport = () => globalThis.window ? supply(active, [doubles(innerWidth, innerHeight, scrollX, scrollY)]) : unsupported
