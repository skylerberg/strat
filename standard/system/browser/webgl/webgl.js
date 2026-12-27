  host.web_dom_render_gl = operation(reader => {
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
        if ([$$webglCommand.BindVertexArray$$, $$webglCommand.Divisor$$,
          $$webglCommand.DrawInstances$$, $$webglCommand.DeleteVertexArray$$].includes(command) && state.version !== 'webgl2') return unsupported
        switch (command) {
          case $$webglCommand.Viewport$$: gl.viewport(number(), number(), number(), number()); break
          case $$webglCommand.Clear$$:
            gl.clearColor(single(), single(), single(), single())
            gl.clear(gl.COLOR_BUFFER_BIT | (flag() ? gl.DEPTH_BUFFER_BIT : 0) | (flag() ? gl.STENCIL_BUFFER_BIT : 0))
            break
          case $$webglCommand.Toggle$$: {
            const capability = [gl.DEPTH_TEST, gl.BLEND, gl.CULL_FACE, gl.SCISSOR_TEST, gl.STENCIL_TEST, gl.DITHER, gl.POLYGON_OFFSET_FILL][number()]
            if (flag()) gl.enable(capability)
            else gl.disable(capability)
            break
          }
          case $$webglCommand.Blend$$: gl.blendFunc(factor(), factor()); break
          case $$webglCommand.Scissor$$: gl.scissor(number(), number(), number(), number()); break
          case $$webglCommand.Link$$: {
            const id = number()
            if (programs.has(id)) throw new Error('Duplicate WebGL program')
            programs.set(id, linkProgram(gl, text(), text()))
            break
          }
          case $$webglCommand.Use$$:
            state.current = resource(programs, number())
            gl.useProgram(state.current)
            break
          case $$webglCommand.Vertices$$:
          case $$webglCommand.Indices$$: {
            const buffer = resource(buffers, number(), () => gl.createBuffer())
            const target = command === $$webglCommand.Vertices$$ ? gl.ARRAY_BUFFER : gl.ELEMENT_ARRAY_BUFFER
            gl.bindBuffer(target, buffer)
            let data
            if (command === $$webglCommand.Vertices$$) data = floatArray(reader)
            else {
              const count = number()
              if (count > 16777216) return tooLarge
              data = new Uint16Array(count)
              for (let i = 0; i < count; i++) data[i] = number()
            }
            gl.bufferData(target, data, [gl.STATIC_DRAW, gl.DYNAMIC_DRAW, gl.STREAM_DRAW][number()])
            break
          }
          case $$webglCommand.Attribute$$: {
            gl.bindBuffer(gl.ARRAY_BUFFER, resource(buffers, number()))
            const location = gl.getAttribLocation(state.current, text())
            if (location < 0) throw new Error('Unknown vertex attribute')
            gl.vertexAttribPointer(location, number(), gl.FLOAT, false, number(), number())
            gl.enableVertexAttribArray(location)
            break
          }
          case $$webglCommand.SetUniform$$: uniform(gl, state.current, reader); break
          case $$webglCommand.Upload$$: {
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
          case $$webglCommand.Bind$$: {
            const texture = resource(textures, number())
            gl.activeTexture(gl.TEXTURE0 + number())
            gl.bindTexture(gl.TEXTURE_2D, texture)
            break
          }
          case $$webglCommand.Draw$$: gl.drawArrays(primitive(), number(), number()); break
          case $$webglCommand.DrawIndexed$$: {
            const mode = primitive()
            gl.bindBuffer(gl.ELEMENT_ARRAY_BUFFER, resource(buffers, number()))
            gl.drawElements(mode, number(), gl.UNSIGNED_SHORT, number())
            break
          }
          case $$webglCommand.DeleteProgram$$: {
            const id = number(), program = resource(programs, id)
            if (state.current === program) {
              gl.useProgram(null)
              state.current = null
            }
            gl.deleteProgram(program)
            programs.delete(id)
            break
          }
          case $$webglCommand.DeleteBuffer$$: {
            const id = number()
            gl.deleteBuffer(resource(buffers, id))
            buffers.delete(id)
            break
          }
          case $$webglCommand.DeleteTexture$$: {
            const id = number()
            gl.deleteTexture(resource(textures, id))
            textures.delete(id)
            break
          }
          case $$webglCommand.BindVertexArray$$: gl.bindVertexArray(flag() ? resource(state.arrays, number(), () => gl.createVertexArray()) : null); break
          case $$webglCommand.Divisor$$: gl.vertexAttribDivisor(number(), number()); break
          case $$webglCommand.DrawInstances$$: gl.drawArraysInstanced(primitive(), number(), number(), number()); break
          case $$webglCommand.BindFramebuffer$$: gl.bindFramebuffer(gl.FRAMEBUFFER, flag() ? resource(state.framebuffers, number(), () => gl.createFramebuffer()) : null); break
          case $$webglCommand.AttachColor$$:
            gl.framebufferTexture2D(gl.FRAMEBUFFER, gl.COLOR_ATTACHMENT0, gl.TEXTURE_2D, resource(textures, number()), 0)
            if (gl.checkFramebufferStatus(gl.FRAMEBUFFER) !== gl.FRAMEBUFFER_COMPLETE) throw new Error('Incomplete framebuffer')
            break
          case $$webglCommand.DeleteVertexArray$$: {
            const id = number()
            gl.deleteVertexArray(resource(state.arrays, id))
            state.arrays.delete(id)
            break
          }
          case $$webglCommand.DeleteFramebuffer$$: {
            const id = number()
            gl.deleteFramebuffer(resource(state.framebuffers, id))
            state.framebuffers.delete(id)
            break
          }
          case $$webglCommand.Apply$$: glOperation(state, reader, false); break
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
