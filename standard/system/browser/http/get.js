  host.web_async_fetch_bytes = runtime.suspend(async (address, length, limit, timeout) => {
    const url = new TextDecoder('utf-8', { fatal: true }).decode(view(address, length))
    let target
    try { target = new URL(url, globalThis.location?.href) } catch { return 0 }
    if (target.username || target.password || !['https:', 'http:'].includes(target.protocol) || target.origin !== globalThis.location?.origin) return 0
    return download(new Request(target, {
      mode: 'same-origin', credentials: 'omit', redirect: 'error', referrerPolicy: 'no-referrer'
    }), limit, timeout)
  }, -3)
