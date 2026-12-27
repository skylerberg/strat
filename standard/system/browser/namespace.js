  const storageNamespace = platform.storageNamespace
  const storagePrefix = typeof storageNamespace === 'string' && storageNamespace.length
    ? 'strat:' + storageNamespace.length + ':' + storageNamespace + ':' : undefined
