  host.web_async_offline_request_notifications = suspendOperation(async () => {
    if (!globalThis.Notification?.requestPermission) return unsupported
    const permission = await Notification.requestPermission()
    return [unsigned(['default', 'granted', 'denied'].indexOf(permission))]
  })
  host.web_async_offline_notify = pending(async reader => {
    const registration = serviceRegistration(reader).registration
    if (!registration.showNotification) return unsupported
    await registration.showNotification(reader.text(), { body: reader.text(), tag: reader.text() })
    return 0
  })
  host.web_async_offline_subscribe_push = pending(async reader => {
    const manager = serviceRegistration(reader).registration.pushManager
    if (!manager) return unsupported
    const subscription = await manager.subscribe({ userVisibleOnly: true, applicationServerKey: reader.payload.slice() })
    return field(JSON.stringify(subscription))
  })
  host.web_async_offline_unsubscribe_push = pending(async (reader, request) => {
    const manager = serviceRegistration(reader).registration.pushManager
    if (!manager) return unsupported
    const subscription = await manager.getSubscription()
    if (request.stopped) return closed
    return [unsigned(subscription ? +await subscription.unsubscribe() : 0)]
  })
  host.web_async_offline_background_sync = pending(async reader => {
    const manager = serviceRegistration(reader).registration.sync
    if (!manager) return unsupported
    await manager.register(reader.text())
    return 0
  })
