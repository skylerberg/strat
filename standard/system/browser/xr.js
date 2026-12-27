  host.web_async_gl_make_xr_compatible = pending(async reader => {
    const { gl } = graphicsContext(reader)
    if (!gl.makeXRCompatible) return unsupported
    await gl.makeXRCompatible()
    return 0
  })
