  host.web_async_identity_permission = pending(async reader => {
    if (!globalThis.navigator?.permissions) return unsupported
    const name = ['camera', 'microphone', 'geolocation', 'notifications', 'clipboard-read', 'clipboard-write',
      'persistent-storage', 'screen-wake-lock', 'midi'][reader.number()]
    try {
      const status = await navigator.permissions.query({ name })
      return [unsigned(['granted', 'prompt', 'denied'].indexOf(status.state))]
    } catch (error) {
      if (error instanceof TypeError) return unsupported
      throw error
    }
  })
