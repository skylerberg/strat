  function passkey(create) {
    return pending(async (reader, request) => {
      const credentials = globalThis.navigator?.credentials
      const type = globalThis.PublicKeyCredential
      const parse = create ? 'parseCreationOptionsFromJSON' : 'parseRequestOptionsFromJSON'
      if (!credentials || !type?.[parse] || !type.prototype.toJSON) return unsupported
      const options = reader.text()
      if (options.length > 1048576) return tooLarge
      const publicKey = type[parse](JSON.parse(options))
      const controller = new AbortController()
      request.cancelWith(() => controller.abort())
      const signal = controller.signal
      const credential = create ? await credentials.create({ publicKey, signal })
        : await credentials.get({ publicKey, signal, mediation: reader.flag() ? 'conditional' : 'optional' })
      if (!credential) return unavailable
      return field(JSON.stringify(credential.toJSON()))
    })
  }
  host.web_async_identity_create_passkey = passkey(true)
  host.web_async_identity_get_passkey = passkey(false)
  host.web_async_identity_prevent_silent_access = suspendOperation(async () => {
    if (!globalThis.navigator?.credentials?.preventSilentAccess) return unsupported
    await navigator.credentials.preventSilentAccess()
    return 0
  })
  host.web_async_identity_platform_authenticator = suspendOperation(async () => {
    if (!globalThis.PublicKeyCredential?.isUserVerifyingPlatformAuthenticatorAvailable) return unsupported
    return [unsigned(+await PublicKeyCredential.isUserVerifyingPlatformAuthenticatorAvailable())]
  })
