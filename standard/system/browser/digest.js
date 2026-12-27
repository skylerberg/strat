  host.web_async_identity_digest = pending(async reader => {
    if (!globalThis.crypto?.subtle) return unsupported
    const algorithm = ['SHA-256', 'SHA-384', 'SHA-512'][reader.number()]
    const bytes = reader.payload
    if (bytes.length > 16777216) return tooLarge
    return field(new Uint8Array(await crypto.subtle.digest(algorithm, bytes)))
  })
