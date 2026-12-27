  function storage(operation) {
    return (address, length) => {
      const namespace = platform.storageNamespace
      if (!namespace) return unavailable
      const prefix = 'strat:' + namespace.length + ':' + namespace + ':'
      try {
        const reader = input(address, length)
        const area = reader.flag() ? globalThis.sessionStorage : globalThis.localStorage
        if (!area) return unsupported
        return operation(area, prefix, reader)
      } catch (error) {
        return error.name === 'QuotaExceededError' ? -10 : unavailable
      }
    }
  }
  function storedKeys(area, prefix) {
    const keys = []
    for (let index = 0; index < area.length; index++) {
      const key = area.key(index)
      if (key?.startsWith(prefix)) keys.push(key.slice(prefix.length))
    }
    return keys
  }
  host.web_storage_get = storage((area, prefix, reader) => {
    const value = area.getItem(prefix + reader.text())
    return supply(active, value === null ? [unsigned(0)] : [unsigned(1), ...field(value)])
  })
  host.web_storage_set = storage((area, prefix, reader) => {
    area.setItem(prefix + reader.text(), reader.text())
    return 0
  })
  host.web_storage_remove = storage((area, prefix, reader) => {
    area.removeItem(prefix + reader.text())
    return 0
  })
  host.web_storage_keys = storage((area, prefix) => {
    const keys = storedKeys(area, prefix)
    return supply(active, [unsigned(keys.length), ...keys.flatMap(field)])
  })
  host.web_storage_clear = storage((area, prefix) => {
    for (const key of storedKeys(area, prefix)) area.removeItem(prefix + key)
    return 0
  })
