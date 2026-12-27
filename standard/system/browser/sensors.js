  function sensorSubscription(start) {
    let detach
    const queue = inbox(1048576, { notify: platform.onEvents, detach: () => detach?.() })
    const id = observations.add({ queue, removals: [] })
    if (id < 0) return id
    try {
      detach = start(queue)
      return [unsigned(id)]
    } catch (error) {
      observations.close(id)
      throw error
    }
  }
  host.web_device_watch_position = operation(reader => {
    const geo = globalThis.navigator?.geolocation
    if (!geo) return unsupported
    const options = { enableHighAccuracy: reader.flag(), timeout: reader.number() }
    return sensorSubscription(queue => {
      const id = geo.watchPosition(position => queue.push([unsigned(4), ...positionFields(position)], geo, true),
        error => queue.stop(positionError(error)), options)
      return () => geo.clearWatch(id)
    })
  })
  host.web_device_watch_sensor = operation(reader => {
    const kind = reader.number(), frequency = reader.number()
    const Sensor = [globalThis.Accelerometer, globalThis.Gyroscope, globalThis.Magnetometer][kind]
    if (!Sensor) return unsupported
    if (!frequency || frequency > 120) return invalid
    return sensorSubscription(queue => {
      const sensor = new Sensor({ frequency })
      sensor.onreading = () => queue.push([unsigned(5), unsigned(kind), doubles(sensor.x, sensor.y, sensor.z, sensor.timestamp)], sensor, true)
      sensor.onerror = event => queue.stop(webError(event.error))
      sensor.start()
      return () => sensor.stop()
    })
  })
