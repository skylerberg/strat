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
  host.web_dom_gl_render = operation(reader => {
    const state = graphicsContext(reader)
    const { gl, programs, buffers, textures } = state
    const { number, single, flag, text } = reader
    const primitive = () => [gl.POINTS, gl.LINES, gl.LINE_LOOP, gl.LINE_STRIP, gl.TRIANGLES, gl.TRIANGLE_STRIP, gl.TRIANGLE_FAN][number()]
    const factor = () => [gl.ZERO, gl.ONE, gl.SRC_ALPHA, gl.ONE_MINUS_SRC_ALPHA, gl.DST_ALPHA, gl.ONE_MINUS_DST_ALPHA][number()]
    function resource(table, id, create) {
      if (!table.has(id)) {
        if (!create) throw new Error('Unknown WebGL resource')
        const object = create()
        if (!object) throw unavailable
        table.set(id, object)
      }
      return table.get(id)
    }
    const count = number()
    let index = 0
    try {
      for (; index < count; index++) {
        const command = number()
        if ([18, 19, 20, 23].includes(command) && state.version !== 'webgl2') return unsupported
        switch (command) {
          case 0: gl.viewport(number(), number(), number(), number()); break
          case 1:
            gl.clearColor(single(), single(), single(), single())
            gl.clear(gl.COLOR_BUFFER_BIT | (flag() ? gl.DEPTH_BUFFER_BIT : 0) | (flag() ? gl.STENCIL_BUFFER_BIT : 0))
            break
          case 2: {
            const capability = [gl.DEPTH_TEST, gl.BLEND, gl.CULL_FACE, gl.SCISSOR_TEST, gl.STENCIL_TEST, gl.DITHER, gl.POLYGON_OFFSET_FILL][number()]
            if (flag()) gl.enable(capability)
            else gl.disable(capability)
            break
          }
          case 3: gl.blendFunc(factor(), factor()); break
          case 4: gl.scissor(number(), number(), number(), number()); break
          case 5: {
            const id = number()
            if (programs.has(id)) throw new Error('Duplicate WebGL program')
            programs.set(id, linkProgram(gl, text(), text()))
            break
          }
          case 6:
            state.current = resource(programs, number())
            gl.useProgram(state.current)
            break
          case 7:
          case 8: {
            const buffer = resource(buffers, number(), () => gl.createBuffer())
            const target = command === 7 ? gl.ARRAY_BUFFER : gl.ELEMENT_ARRAY_BUFFER
            gl.bindBuffer(target, buffer)
            let data
            if (command === 7) data = floatArray(reader)
            else {
              const count = number()
              if (count > 16777216) return tooLarge
              data = new Uint16Array(count)
              for (let i = 0; i < count; i++) data[i] = number()
            }
            gl.bufferData(target, data, [gl.STATIC_DRAW, gl.DYNAMIC_DRAW, gl.STREAM_DRAW][number()])
            break
          }
          case 9: {
            gl.bindBuffer(gl.ARRAY_BUFFER, resource(buffers, number()))
            const location = gl.getAttribLocation(state.current, text())
            if (location < 0) throw new Error('Unknown vertex attribute')
            gl.vertexAttribPointer(location, number(), gl.FLOAT, false, number(), number())
            gl.enableVertexAttribArray(location)
            break
          }
          case 10: uniform(gl, state.current, reader); break
          case 11: {
            const id = number(), width = number(), height = number(), bytes = reader.data()
            if (!width || !height || width * height * 4 !== bytes.length) return invalid
            const filter = flag() ? gl.LINEAR : gl.NEAREST
            gl.bindTexture(gl.TEXTURE_2D, resource(textures, id, () => gl.createTexture()))
            gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_MIN_FILTER, filter)
            gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_MAG_FILTER, filter)
            gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_WRAP_S, gl.CLAMP_TO_EDGE)
            gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_WRAP_T, gl.CLAMP_TO_EDGE)
            gl.texImage2D(gl.TEXTURE_2D, 0, gl.RGBA, width, height, 0, gl.RGBA, gl.UNSIGNED_BYTE, bytes)
            break
          }
          case 12: {
            const texture = resource(textures, number())
            gl.activeTexture(gl.TEXTURE0 + number())
            gl.bindTexture(gl.TEXTURE_2D, texture)
            break
          }
          case 13: gl.drawArrays(primitive(), number(), number()); break
          case 14: {
            const mode = primitive()
            gl.bindBuffer(gl.ELEMENT_ARRAY_BUFFER, resource(buffers, number()))
            gl.drawElements(mode, number(), gl.UNSIGNED_SHORT, number())
            break
          }
          case 15: {
            const id = number(), program = resource(programs, id)
            if (state.current === program) {
              gl.useProgram(null)
              state.current = null
            }
            gl.deleteProgram(program)
            programs.delete(id)
            break
          }
          case 16: {
            const id = number()
            gl.deleteBuffer(resource(buffers, id))
            buffers.delete(id)
            break
          }
          case 17: {
            const id = number()
            gl.deleteTexture(resource(textures, id))
            textures.delete(id)
            break
          }
          case 18: gl.bindVertexArray(flag() ? resource(state.arrays, number(), () => gl.createVertexArray()) : null); break
          case 19: gl.vertexAttribDivisor(number(), number()); break
          case 20: gl.drawArraysInstanced(primitive(), number(), number(), number()); break
          case 21: gl.bindFramebuffer(gl.FRAMEBUFFER, flag() ? resource(state.framebuffers, number(), () => gl.createFramebuffer()) : null); break
          case 22:
            gl.framebufferTexture2D(gl.FRAMEBUFFER, gl.COLOR_ATTACHMENT0, gl.TEXTURE_2D, resource(textures, number()), 0)
            if (gl.checkFramebufferStatus(gl.FRAMEBUFFER) !== gl.FRAMEBUFFER_COMPLETE) throw new Error('Incomplete framebuffer')
            break
          case 23: {
            const id = number()
            gl.deleteVertexArray(resource(state.arrays, id))
            state.arrays.delete(id)
            break
          }
          case 24: {
            const id = number()
            gl.deleteFramebuffer(resource(state.framebuffers, id))
            state.framebuffers.delete(id)
            break
          }
          case 25: glOperation(state, reader, false); break
          default: return invalid
        }
        const error = gl.getError()
        if (error === gl.CONTEXT_LOST_WEBGL) return contextLost
        if (error !== gl.NO_ERROR) throw new Error('WebGL error ' + error)
      }
      return [unsigned(0)]
    } catch (error) {
      if (typeof error === 'number') return error
      return [unsigned(1), unsigned(index), ...field(error.message.slice(0, 4096))]
    }
  })
  host.web_dom_gl_pixels = operation(reader => {
    const { gl } = graphicsContext(reader)
    const [x, y, width, height] = region(reader)
    const bytes = new Uint8Array(width * height * 4)
    gl.readPixels(x, y, width, height, gl.RGBA, gl.UNSIGNED_BYTE, bytes)
    return gl.getError() === gl.NO_ERROR ? field(bytes) : invalid
  })
