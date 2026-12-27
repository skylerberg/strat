  host.web_async_http_fetch_request = runtime.suspend(async (address, length, body, size, limit, timeout) => {
    const reader = input(address, length)
    const method = reader.text(), url = reader.text()
    try {
      const headers = new Headers()
      for (let count = reader.number(); count > 0; count--) headers.append(reader.text(), reader.text())
      const mode = reader.flag() ? 'cors' : 'same-origin'
      const credentials = ['omit', 'same-origin', 'include'][reader.number()]
      const redirect = reader.flag() ? 'follow' : 'error'
      const content = reader.flag() ? view(body, size).slice() : undefined
      const target = new URL(url, globalThis.location?.href)
      if (!['http:', 'https:'].includes(target.protocol) || (mode === 'same-origin' && target.origin !== globalThis.location?.origin)) return invalid
      const options = { method, headers, mode, credentials, redirect, body: content, referrerPolicy: 'no-referrer' }
      return download(new Request(target, options), limit, timeout, response => {
        const entries = Array.from(response.headers)
        const parts = [unsigned(entries.length)]
        let count = parts[0].length
        for (const [name, value] of entries) {
          const pair = [...field(name), ...field(value)]
          for (const bytes of pair) count += bytes.length
          if (count > 65536) return undefined
          parts.push(...pair)
        }
        return parts
      })
    } catch { return invalid }
  }, -3)
  host.web_http_headers = () => {
    return active.headers.reduce((size, bytes) => size + bytes.length, 0)
  }
