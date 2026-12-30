  const midiSessions = resources(16, session => {
    for (const close of session.pending) close()
    session.queue.stop(closed)
    for (const port of session.open) {
      port.removeEventListener('midimessage', session.receive)
      port.close().catch(() => {})
    }
  })
  function midiPortFields(port) {
    const fields = [...field(port.id), unsigned(+(port.type === 'output'))]
    for (const value of [port.manufacturer, port.name, port.version]) {
      if (value == null) fields.push(unsigned(0))
      else fields.push(unsigned(1), ...field(value))
    }
    fields.push(unsigned(+(port.state === 'connected')), unsigned(['open', 'closed', 'pending'].indexOf(port.connection)))
    return fields
  }
  function openMidi(access) {
    const queue = inbox(1048576, { notify: platform.onEvents, detach: () => access.removeEventListener('statechange', changed) })
    function changed(event) {
      if (event.port) queue.push([unsigned(0), ...midiPortFields(event.port)])
    }
    function receive(event) {
      if (!event.data) return
      if (event.data.length > 1048576) return queue.stop(tooLarge)
      queue.push([unsigned(1), ...field(event.currentTarget.id), doubles(event.timeStamp), ...field(event.data.slice())])
    }
    const id = midiSessions.add({ access, queue, receive, open: new Set(), pending: new Set(), changing: new Set() })
    if (id < 0) return id
    try { access.addEventListener('statechange', changed) }
    catch (error) { midiSessions.close(id); throw error }
    return [unsigned(id)]
  }
  function midiSession(reader) {
    const session = midiSessions.get(reader.number())
    if (!session) throw closed
    return session
  }
  function midiOutput(reader) {
    const session = midiSession(reader)
    const output = session.access.outputs.get(reader.text())
    if (!output) throw unavailable
    return { session, output }
  }
  host.web_device_midi_info = operation(reader => {
    const { access } = midiSession(reader)
    const ports = [...access.inputs.values(), ...access.outputs.values()]
    if (ports.length > 4096) return tooLarge
    return [unsigned(+access.sysexEnabled), unsigned(ports.length), ...ports.flatMap(midiPortFields)]
  })
  host.web_device_send_midi = operation(reader => {
    const { session, output } = midiOutput(reader)
    const timestamp = reader.double()
    if (timestamp < 0 || !reader.payload.length) return invalid
    if (reader.payload.length > 1048576) return tooLarge
    if (session.changing.has(output)) return busy
    output.send(reader.payload, timestamp)
    session.open.add(output)
    return 0
  })
  host.web_device_clear_midi = operation(reader => {
    const { output } = midiOutput(reader)
    output.clear()
    return 0
  })
  host.web_device_poll_midi = (address, length) => {
    const session = midiSessions.get(input(address, length).number())
    return session ? session.queue.poll(active) : closed
  }
  host.web_device_close_midi = operation(reader => { midiSessions.close(reader.number()); return 0 })
