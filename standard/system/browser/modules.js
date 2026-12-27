  function moduleURL(modules, name) {
    if (!modules || !Object.hasOwn(modules, name)) throw denied
    const url = new URL(modules[name], location.href)
    if (url.username || url.password || url.origin !== location.origin || !['http:', 'https:'].includes(url.protocol)) throw denied
    return url.href
  }
