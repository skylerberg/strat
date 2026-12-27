  host.web_matches_media = operation(reader => globalThis.matchMedia ? [unsigned(+matchMedia(reader.text()).matches)] : unsupported)
