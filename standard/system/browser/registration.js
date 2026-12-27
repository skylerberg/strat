  const registrations = resources(32, () => {})
  function serviceRegistration(reader) {
    const entry = registrations.get(reader.number())
    if (!entry) throw closed
    return entry
  }
  host.web_offline_release_service = operation(reader => { registrations.close(reader.number()); return 0 })
