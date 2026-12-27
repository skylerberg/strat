  function httpRequest(address, length, body, size) {
    const reader = input(address, length)
    const method = reader.text(), url = reader.text()
    const headers = new Headers()
    for (let count = reader.number(); count > 0; count--) headers.append(reader.text(), reader.text())
    const mode = reader.flag() ? 'cors' : 'same-origin'
    const credentials = ['omit', 'same-origin', 'include'][reader.number()]
    const redirect = reader.flag() ? 'follow' : 'error'
    const content = reader.flag() ? view(body, size).slice() : undefined
    const target = new URL(url, globalThis.location?.href)
    if (!['http:', 'https:'].includes(target.protocol) || (mode === 'same-origin' && target.origin !== globalThis.location?.origin)) throw invalid
    return new Request(target, { method, headers, mode, credentials, redirect, body: content, referrerPolicy: 'no-referrer' })
  }
  function responseHeaders(response) {
    const entries = Array.from(response.headers)
    const parts = [unsigned(entries.length)]
    let count = parts[0].length
    for (const [name, value] of entries) {
      const pair = [...field(name), ...field(value)]
      for (const bytes of pair) count += bytes.length
      if (count > 65536) throw -2
      parts.push(...pair)
    }
    return parts
  }
  function responseFields(response, id) {
    if (response.url.length > 65536) throw -2
    return [unsigned(response.status), ...responseHeaders(response), ...field(response.url),
      unsigned(+response.redirected), unsigned(id)]
  }
