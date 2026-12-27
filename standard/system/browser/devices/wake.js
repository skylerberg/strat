  const wakeLocks = resources(16, lock => {
    if (!lock.released) lock.release().catch(() => {})
  })
  host.web_device_release_wake = operation(reader => { wakeLocks.close(reader.number()); return 0 })
