  const sendGroups = resources(256, ({ state, release }) => state.groups.delete(release))
  function sendOptions(reader, state) {
    let sendGroup
    if (reader.flag()) {
      const entry = sendGroups.get(reader.number())
      if (!entry) throw closed
      if (entry.state !== state) throw invalid
      sendGroup = entry.group
    }
    const packed = reader.number()
    const sendOrder = (packed >>> 1) ^ -(packed & 1)
    return { sendGroup, sendOrder, waitUntilAvailable: reader.flag() }
  }
  host.web_wt_create_send_group = operation(reader => {
    const state = transportState(reader)
    if (!state.transport.createSendGroup) return unsupported
    const group = state.transport.createSendGroup()
    const release = () => sendGroups.close(id)
    const id = sendGroups.add({ state, group, release })
    if (id < 0) return id
    state.groups.add(release)
    return [unsigned(id)]
  })
  host.web_wt_release_send_group = operation(reader => {
    sendGroups.close(reader.number())
    return 0
  })
