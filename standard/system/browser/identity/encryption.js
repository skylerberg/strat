  host.web_async_identity_generate_key = suspendOperation(async request => {
    if (!globalThis.crypto?.subtle) return unsupported
    const key = await crypto.subtle.generateKey({ name: 'AES-GCM', length: 256 }, false, ['encrypt', 'decrypt'])
    if (request.stopped) return closed
    const id = encryptionKeys.add(key)
    return id < 0 ? id : [unsigned(id)]
  })
  function authenticatedEncryption(seal) {
    return pending(async reader => {
      const key = encryptionKeys.get(reader.number())
      if (!key) return closed
      const iv = seal ? crypto.getRandomValues(new Uint8Array(12)) : reader.data()
      const input = reader.data(), additionalData = reader.data()
      if (iv.length !== 12) return invalid
      if (input.length > 16777216 + (seal ? 0 : 16) || additionalData.length > 1048576) return tooLarge
      const algorithm = { name: 'AES-GCM', iv, additionalData, tagLength: 128 }
      const result = await crypto.subtle[seal ? 'encrypt' : 'decrypt'](algorithm, key, input)
      const output = field(new Uint8Array(result))
      return seal ? [...field(iv), ...output] : output
    })
  }
  host.web_async_identity_seal = authenticatedEncryption(true)
  host.web_async_identity_unseal = authenticatedEncryption(false)
