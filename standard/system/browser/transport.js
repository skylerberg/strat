  const transports = resources(16, state => {
    for (const close of state.streams) close()
    state.transport.close()
  })
  host.web_network_close_transport = operation(reader => { transports.close(reader.number()); return 0 })
