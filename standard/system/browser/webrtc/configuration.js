  const icePolicies = ['all', 'relay']
  const bundlePolicies = ['balanced', 'max-compat', 'max-bundle']
  function peerConfiguration(reader) {
    const count = reader.number()
    if (count > 16) throw tooLarge
    const iceServers = Array.from({ length: count }, () => {
      const size = reader.number()
      if (!size || size > 64) throw invalid
      const urls = Array.from({ length: size }, reader.text)
      return { urls, username: reader.text(), credential: reader.text() }
    })
    const iceTransportPolicy = icePolicies[reader.number()]
    const bundlePolicy = bundlePolicies[reader.number()]
    const iceCandidatePoolSize = reader.number()
    if (iceCandidatePoolSize > 255) throw invalid
    return { iceServers, iceTransportPolicy, bundlePolicy, iceCandidatePoolSize }
  }
  host.web_link_configured_peer = operation(reader => openPeer(peerConfiguration(reader)))
  host.web_link_configure_peer = operation(reader => {
    const connection = peerEntry(reader).connection
    connection.setConfiguration({ ...connection.getConfiguration(), ...peerConfiguration(reader) })
    return 0
  })
  host.web_link_peer_configuration = operation(reader => {
    const config = peerEntry(reader).connection.getConfiguration()
    const ice = icePolicies.indexOf(config.iceTransportPolicy)
    const bundle = bundlePolicies.indexOf(config.bundlePolicy)
    if (ice < 0 || bundle < 0) return unsupported
    const parts = [unsigned(config.iceServers.length)]
    for (const server of config.iceServers) {
      const urls = [server.urls].flat()
      parts.push(unsigned(urls.length), ...urls.flatMap(field), ...field(server.username ?? ''), ...field(server.credential ?? ''))
    }
    return [...parts, unsigned(ice), unsigned(bundle), unsigned(config.iceCandidatePoolSize)]
  })
