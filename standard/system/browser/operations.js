  const denied = -12, contextLost = -13, tooLarge = -2
  function webError(error) {
    if (Number.isInteger(error) && error < 0 && error >= -16) return error
    switch (error?.name) {
      case 'NotAllowedError':
      case 'SecurityError': return denied
      case 'NotSupportedError': return unsupported
      case 'NotFoundError':
      case 'NotReadableError':
      case 'InvalidStateError': return unavailable
      case 'ConstraintError': return -14
      case 'NoModificationAllowedError': return busy
      case 'QuotaExceededError': return -10
      case 'AbortError': return -3
      case 'NetworkError': return -11
      case 'TimeoutError': return -1
      case 'DataError':
      case 'DataCloneError':
      case 'IndexSizeError':
      case 'SyntaxError':
      case 'RangeError':
      case 'TypeError': return invalid
      default: return -16
    }
  }
  function operation(run) {
    return (address, length, payload, size) => {
      try { return supply(active, run(input(address, length, payload, size))) }
      catch (error) { return webError(error) }
    }
  }
