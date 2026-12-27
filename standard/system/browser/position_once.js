  host.web_async_device_position = pending(reader => {
    if (!globalThis.navigator?.geolocation) return unsupported
    const options = { enableHighAccuracy: reader.flag(), timeout: reader.number() }
    return new Promise(resolve => navigator.geolocation.getCurrentPosition(
      position => resolve(positionFields(position)), error => resolve(positionError(error)), options))
  })
