  host.web_async_offline_register_service = pending(async (reader, request) => {
    if (!globalThis.navigator?.serviceWorker) return unsupported
    const url = moduleURL(platform.serviceWorkers, reader.text())
    const entry = {}
    const id = registrations.add(entry)
    if (id < 0) return id
    request.cancelWith(() => registrations.close(id))
    try {
      entry.registration = await navigator.serviceWorker.register(url, { type: 'module' })
      return [unsigned(id)]
    } catch (error) {
      registrations.close(id)
      throw error
    }
  })
  host.web_async_offline_update_service = pending(async reader => {
    await serviceRegistration(reader).registration.update()
    return 0
  })
  host.web_async_offline_unregister_service = pending(async reader => {
    const id = reader.number(), entry = registrations.get(id)
    if (!entry?.registration) return closed
    const removed = await entry.registration.unregister()
    registrations.close(id)
    return [unsigned(+removed)]
  })
