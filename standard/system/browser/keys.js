  const encryptionKeys = resources(128, () => {})
  host.web_identity_release_key = operation(reader => { encryptionKeys.close(reader.number()); return 0 })
