  host.web_forms_history_state = () => {
    if (!globalThis.history) return unsupported
    try {
      const value = history.state
      if (value == null) return supply(active, [unsigned(0)])
      if (!(value instanceof Uint8Array)) return invalid
      if (value.length > 1048576) return tooLarge
      return supply(active, [unsigned(1), ...field(value)])
    } catch (error) { return webError(error) }
  }
