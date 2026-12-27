  const graphics = new WeakMap()
  function graphicsContext(reader, inspect = false) {
    const canvas = surface(reader)
    const version = reader.flag() ? 'webgl2' : 'webgl'
    const cached = graphics.get(canvas)
    if (cached) {
      if (cached.version !== version) throw invalid
      if (!inspect && cached.gl.isContextLost()) throw contextLost
      return cached
    }
    const gl = canvas.getContext(version)
    if (!gl) throw unsupported
    if (gl.isContextLost()) throw contextLost
    const programs = new Map(), buffers = new Map(), textures = new Map()
    const arrays = new Map(), framebuffers = new Map()
    const shaders = new Map()
    const renderbuffers = new Map()
    const queries = new Map()
    const samplers = new Map()
    const syncs = new Map()
    const feedbacks = new Map()
    const state = { arrays, feedbacks, syncs, samplers, queries, renderbuffers, shaders, framebuffers, version, gl, programs, buffers, textures, current: null }
    graphics.set(canvas, state)
    function clear() {
      shaders.clear()
      renderbuffers.clear()
      queries.clear()
      samplers.clear()
      syncs.clear()
      feedbacks.clear()
      arrays.clear()
      framebuffers.clear()
      programs.clear()
      buffers.clear()
      textures.clear()
      state.current = null
    }
    canvas.addEventListener('webglcontextlost', clear)
    onRemoval(canvas, () => {
      canvas.removeEventListener('webglcontextlost', clear)
      graphics.delete(canvas)
      gl.useProgram(null)
      for (const value of shaders.values()) gl.deleteShader(value)
      for (const value of renderbuffers.values()) gl.deleteRenderbuffer(value)
      for (const value of queries.values()) gl.deleteQuery(value)
      for (const value of samplers.values()) gl.deleteSampler(value)
      for (const value of syncs.values()) gl.deleteSync(value)
      for (const value of feedbacks.values()) gl.deleteTransformFeedback(value)
      for (const array of arrays.values()) gl.deleteVertexArray(array)
      for (const target of framebuffers.values()) gl.deleteFramebuffer(target)
      for (const program of programs.values()) gl.deleteProgram(program)
      for (const buffer of buffers.values()) gl.deleteBuffer(buffer)
      for (const texture of textures.values()) gl.deleteTexture(texture)
      clear()
    })
    return state
  }
  function linkProgram(gl, vertex, fragment) {
    const program = gl.createProgram()
    if (!program) throw unavailable
    function attach(type, source) {
      const shader = gl.createShader(type)
      if (!shader) throw unavailable
      try {
        gl.shaderSource(shader, source)
        gl.compileShader(shader)
        if (!gl.getShaderParameter(shader, gl.COMPILE_STATUS)) throw new Error(gl.getShaderInfoLog(shader))
        gl.attachShader(program, shader)
      } finally { gl.deleteShader(shader) }
    }
    try {
      attach(gl.VERTEX_SHADER, vertex)
      attach(gl.FRAGMENT_SHADER, fragment)
      gl.linkProgram(program)
      if (!gl.getProgramParameter(program, gl.LINK_STATUS)) throw new Error(gl.getProgramInfoLog(program))
      return program
    } catch (error) {
      gl.deleteProgram(program)
      throw error
    }
  }
  function floatArray(reader) {
    const length = reader.number()
    const bytes = reader.take(length * 4)
    if (bytes.byteOffset % 4 === 0) return new Float32Array(bytes.buffer, bytes.byteOffset, length)
    return new Float32Array(bytes.slice().buffer)
  }
  function uniform(gl, program, reader) {
    const location = gl.getUniformLocation(program, reader.text())
    if (location === null) throw new Error('Unknown uniform')
    const kind = reader.number()
    if (kind < 4) {
      const components = Array.from({ length: kind + 1 }, reader.single)
      gl['uniform' + components.length + 'f'](location, ...components)
    } else if (kind === 7) {
      const bits = reader.number()
      gl.uniform1i(location, (bits >>> 1) ^ -(bits & 1))
    } else {
      const values = floatArray(reader), size = kind - 2
      if (values.length !== size * size) throw invalid
      gl['uniformMatrix' + size + 'fv'](location, false, values)
    }
  }
