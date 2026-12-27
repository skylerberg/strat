  const denied = -12, contextLost = -13, tooLarge = -2
  function webError(error) {
    if (typeof error === 'number') return error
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
      default: return invalid
    }
  }
  function operation(run) {
    return (address, length) => {
      try { return supply(active, run(input(address, length))) }
      catch (error) { return webError(error) }
    }
  }
