  function positionFields(position) {
    const { latitude, longitude, accuracy, altitude, speed } = position.coords
    const optional = value => value == null ? [unsigned(0)] : [unsigned(1), doubles(value)]
    return [doubles(latitude, longitude, accuracy), ...optional(altitude), ...optional(speed), doubles(position.timestamp)]
  }
  function positionError(error) {
    return error.code === 1 ? denied : error.code === 3 ? -1 : unavailable
  }
