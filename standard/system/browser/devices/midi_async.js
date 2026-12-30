  host.web_async_device_request_midi = pending(async (reader, request) => {
    if (!globalThis.navigator?.requestMIDIAccess) return unsupported
    const access = await navigator.requestMIDIAccess({ sysex: reader.flag(), software: reader.flag() })
    if (request.stopped) return closed
    return openMidi(access)
  })
  host.web_async_device_set_midi_port = pending(async (reader, request) => {
    const session = midiSession(reader)
    const output = reader.flag(), id = reader.text(), opened = reader.flag()
    const port = (output ? session.access.outputs : session.access.inputs).get(id)
    if (!port) return unavailable
    if (session.changing.has(port)) return busy
    session.changing.add(port)
    session.pending.add(request.close)
    try {
      if (opened) {
        await port.open()
        if (request.stopped) {
          await port.close()
          return closed
        }
        session.open.add(port)
        if (!output) port.addEventListener('midimessage', session.receive)
      } else {
        await port.close()
        if (!output) port.removeEventListener('midimessage', session.receive)
        session.open.delete(port)
      }
      return 0
    } finally {
      session.pending.delete(request.close)
      session.changing.delete(port)
    }
  })
  host.web_async_device_next_midi = runtime.suspend(async (address, length) => {
    const session = midiSessions.get(input(address, length).number())
    return session ? session.queue.wait(active) : closed
  }, -3)
