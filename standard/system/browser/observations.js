  const observations = resources(256, entry => {
    for (const detach of entry.removals) detach()
    entry.queue.stop(closed)
  })
  host.web_dom_observation_close = id => {
    observations.close(id >>> 0)
    return 0
  }
  host.web_dom_observation_poll = id => {
    const entry = observations.get(id >>> 0)
    return entry ? entry.queue.poll(active) : closed
  }
