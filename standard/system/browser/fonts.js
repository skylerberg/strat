  const fonts = resources(64, face => document.fonts.delete(face))
  host.web_motion_release_font = operation(reader => { fonts.close(reader.number()); return 0 })
  host.web_motion_font_available = operation(reader =>
    globalThis.document?.fonts ? [unsigned(+document.fonts.check(reader.text(), reader.text()))] : unsupported)
