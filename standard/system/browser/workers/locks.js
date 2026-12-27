  const locks = resources(64, release => release())
  host.web_workers_release_lock = operation(reader => { locks.close(reader.number()); return 0 })
