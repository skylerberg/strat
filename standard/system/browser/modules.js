  function moduleURL(name) {
    if (!platform.modules || !Object.hasOwn(platform.modules, name)) throw denied
    const url = new URL(platform.modules[name], location.href)
    if (url.origin !== location.origin || !['http:', 'https:'].includes(url.protocol)) throw denied
    return url.href
  }
