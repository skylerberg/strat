  function glOperation(state, reader, inspect) {
    const { gl } = state
    const { number, single, double, text, flag } = reader
    function integer() {
      const bits = number()
      return (bits >>> 1) ^ -(bits & 1)
    }
    function list(read) {
      const count = number()
      if (count > 1048576) throw tooLarge
      return Array.from({ length: count }, read)
    }
    function location() {
      const value = gl.getUniformLocation(state.current, text())
      if (!value) throw invalid
      return value
    }
    function lookup(table) {
      const value = table.get(number())
      if (!value) throw invalid
      return value
    }
    function create(table, allocate) {
      const id = number()
      if (table.has(id)) throw invalid
      if (table.size >= 4096) throw overflow
      const value = allocate()
      if (!value) throw unavailable
      table.set(id, value)
    }
    function remove(table, dispose) {
      const id = number(), value = table.get(id)
      if (!value) throw invalid
      dispose(value)
      table.delete(id)
    }
    function constant(name) {
      if (!/^[A-Z][A-Z0-9_]*$/.test(name) || typeof gl[name] !== 'number') throw invalid
      return gl[name]
    }
    function bufferBytes(target, offset, size) {
      if (size > 16777216) throw tooLarge
      const bytes = new Uint8Array(size)
      gl.getBufferSubData(target, offset, bytes)
      return bytes
    }
    function property(value) {
      if (value === undefined) throw unsupported
      return value
    }
    function identifier(table, object) {
      for (const [id, value] of table) if (value === object) return id
      throw invalid
    }
    const command = number()
    if (inspect) {
      if (command >= 37 && command <= 56 && state.version !== 'webgl2') throw unsupported
      switch (command) {
        case 0: return property(gl.drawingBufferWidth)
        case 1: return property(gl.drawingBufferHeight)
        case 2: return property(gl.drawingBufferFormat)
        case 3: return property(gl.drawingBufferColorSpace)
        case 4: return property(gl.unpackColorSpace)
        case 5: return gl.getContextAttributes()
        case 6: return gl.isContextLost()
        case 7: return gl.getSupportedExtensions()
        case 8: return !!gl.getExtension(text())
        case 9: return gl.checkFramebufferStatus(number())
        case 10: return gl.getActiveAttrib(lookup(state.programs), number())
        case 11: return gl.getActiveUniform(lookup(state.programs), number())
        case 12: return (gl.getAttachedShaders(lookup(state.programs)) ?? []).map(shader => identifier(state.shaders, shader))
        case 13: return gl.getAttribLocation(lookup(state.programs), text())
        case 14: return gl.getBufferParameter(number(), number())
        case 15: return gl.getParameter(number())
        case 16: return gl.getError()
        case 17: return gl.getFramebufferAttachmentParameter(number(), number(), number())
        case 18: return gl.getProgramParameter(lookup(state.programs), number())
        case 19: return gl.getProgramInfoLog(lookup(state.programs))
        case 20: return gl.getRenderbufferParameter(number(), number())
        case 21: return gl.getShaderParameter(lookup(state.shaders), number())
        case 22: return gl.getShaderPrecisionFormat(number(), number())
        case 23: return gl.getShaderInfoLog(lookup(state.shaders))
        case 24: return gl.getShaderSource(lookup(state.shaders))
        case 25: return gl.getTexParameter(number(), number())
        case 26: return gl.getUniform(state.current, location())
        case 27: return gl.getUniformLocation(lookup(state.programs), text()) !== null
        case 28: return gl.getVertexAttrib(number(), number())
        case 29: return gl.getVertexAttribOffset(number(), number())
        case 30: return gl.isBuffer(state.buffers.get(number()) ?? null)
        case 31: return gl.isEnabled(number())
        case 32: return gl.isFramebuffer(state.framebuffers.get(number()) ?? null)
        case 33: return gl.isProgram(state.programs.get(number()) ?? null)
        case 34: return gl.isRenderbuffer(state.renderbuffers.get(number()) ?? null)
        case 35: return gl.isShader(state.shaders.get(number()) ?? null)
        case 36: return gl.isTexture(state.textures.get(number()) ?? null)
        case 37: return bufferBytes(number(), number(), number())
        case 38: return gl.getInternalformatParameter(number(), number(), number())
        case 39: return gl.getFragDataLocation(lookup(state.programs), text())
        case 40: return gl.isQuery(state.queries.get(number()) ?? null)
        case 41: return gl.getQuery(number(), number())
        case 42: return gl.getQueryParameter(lookup(state.queries), number())
        case 43: return gl.isSampler(state.samplers.get(number()) ?? null)
        case 44: return gl.getSamplerParameter(lookup(state.samplers), number())
        case 45: return gl.isSync(state.syncs.get(number()) ?? null)
        case 46: return gl.clientWaitSync(lookup(state.syncs), number(), double())
        case 47: return gl.getSyncParameter(lookup(state.syncs), number())
        case 48: return gl.isTransformFeedback(state.feedbacks.get(number()) ?? null)
        case 49: return gl.getTransformFeedbackVarying(lookup(state.programs), number())
        case 50: return gl.getIndexedParameter(number(), number())
        case 51: return gl.getUniformIndices(lookup(state.programs), list(text))
        case 52: return gl.getActiveUniforms(lookup(state.programs), list(number), number())
        case 53: return gl.getUniformBlockIndex(lookup(state.programs), text())
        case 54: return gl.getActiveUniformBlockParameter(lookup(state.programs), number(), number())
        case 55: return gl.getActiveUniformBlockName(lookup(state.programs), number())
        case 56: return gl.isVertexArray(state.arrays.get(number()) ?? null)
        case 57: return constant(text())
        case 58: return gl.canvas
        default: throw invalid
      }
    }
    if (((command >= 65 && command <= 127) || command === 132) && state.version !== 'webgl2') throw unsupported
    switch (command) {
      case 0: if (!gl.drawingBufferStorage) throw unsupported; gl.drawingBufferStorage(number(), number(), number()); break
      case 1: gl.attachShader(lookup(state.programs), lookup(state.shaders)); break
      case 2: gl.bindAttribLocation(lookup(state.programs), number(), text()); break
      case 3: gl.bindRenderbuffer(number(), flag() ? lookup(state.renderbuffers) : null); break
      case 4: gl.blendColor(single(), single(), single(), single()); break
      case 5: gl.blendEquation(number()); break
      case 6: gl.blendEquationSeparate(number(), number()); break
      case 7: gl.blendFuncSeparate(number(), number(), number(), number()); break
      case 8: gl.clearDepth(single()); break
      case 9: gl.clearStencil(integer()); break
      case 10: gl.colorMask(flag(), flag(), flag(), flag()); break
      case 11: gl.copyTexImage2D(number(), integer(), number(), integer(), integer(), number(), number(), integer()); break
      case 12: gl.copyTexSubImage2D(number(), integer(), integer(), integer(), integer(), integer(), number(), number()); break
      case 13: create(state.renderbuffers, () => gl.createRenderbuffer()); break
      case 14: create(state.shaders, () => gl.createShader(number())); break
      case 15: gl.cullFace(number()); break
      case 16: remove(state.renderbuffers, value => gl.deleteRenderbuffer(value)); break
      case 17: remove(state.shaders, value => gl.deleteShader(value)); break
      case 18: gl.depthFunc(number()); break
      case 19: gl.depthMask(flag()); break
      case 20: gl.depthRange(single(), single()); break
      case 21: gl.detachShader(lookup(state.programs), lookup(state.shaders)); break
      case 22: gl.disableVertexAttribArray(number()); break
      case 23: gl.finish(); break
      case 24: gl.flush(); break
      case 25: gl.framebufferRenderbuffer(number(), number(), number(), flag() ? lookup(state.renderbuffers) : null); break
      case 26: gl.frontFace(number()); break
      case 27: gl.generateMipmap(number()); break
      case 28: gl.hint(number(), number()); break
      case 29: gl.lineWidth(single()); break
      case 30: gl.pixelStorei(number(), integer()); break
      case 31: gl.polygonOffset(single(), single()); break
      case 32: gl.renderbufferStorage(number(), number(), number(), number()); break
      case 33: gl.sampleCoverage(single(), flag()); break
      case 34: gl.stencilFunc(number(), integer(), number()); break
      case 35: gl.stencilFuncSeparate(number(), number(), integer(), number()); break
      case 36: gl.stencilMask(number()); break
      case 37: gl.stencilMaskSeparate(number(), number()); break
      case 38: gl.stencilOp(number(), number(), number()); break
      case 39: gl.stencilOpSeparate(number(), number(), number(), number()); break
      case 40: gl.texParameterf(number(), number(), single()); break
      case 41: gl.uniform2i(location(), integer(), integer()); break
      case 42: gl.uniform3i(location(), integer(), integer(), integer()); break
      case 43: gl.uniform4i(location(), integer(), integer(), integer(), integer()); break
      case 44: gl.validateProgram(lookup(state.programs)); break
      case 45: gl.vertexAttrib1f(number(), single()); break
      case 46: gl.vertexAttrib2f(number(), single(), single()); break
      case 47: gl.vertexAttrib3f(number(), single(), single(), single()); break
      case 48: gl.vertexAttrib4f(number(), single(), single(), single(), single()); break
      case 49: gl.vertexAttrib1fv(number(), floatArray(reader)); break
      case 50: gl.vertexAttrib2fv(number(), floatArray(reader)); break
      case 51: gl.vertexAttrib3fv(number(), floatArray(reader)); break
      case 52: gl.vertexAttrib4fv(number(), floatArray(reader)); break
      case 53: gl.bufferSubData(number(), number(), reader.data()); break
      case 54: gl.compressedTexImage2D(number(), integer(), number(), number(), number(), integer(), reader.data()); break
      case 55: gl.compressedTexSubImage2D(number(), integer(), integer(), integer(), number(), number(), number(), reader.data()); break
      case 56: gl.texSubImage2D(number(), integer(), integer(), integer(), number(), number(), number(), number(), reader.data()); break
      case 57: gl.uniform1fv(location(), floatArray(reader)); break
      case 58: gl.uniform2fv(location(), floatArray(reader)); break
      case 59: gl.uniform3fv(location(), floatArray(reader)); break
      case 60: gl.uniform4fv(location(), floatArray(reader)); break
      case 61: gl.uniform1iv(location(), list(integer)); break
      case 62: gl.uniform2iv(location(), list(integer)); break
      case 63: gl.uniform3iv(location(), list(integer)); break
      case 64: gl.uniform4iv(location(), list(integer)); break
      case 65: gl.copyBufferSubData(number(), number(), number(), number(), number()); break
      case 66: gl.blitFramebuffer(integer(), integer(), integer(), integer(), integer(), integer(), integer(), integer(), number(), number()); break
      case 67: gl.framebufferTextureLayer(number(), number(), flag() ? lookup(state.textures) : null, integer(), integer()); break
      case 68: gl.invalidateFramebuffer(number(), list(number)); break
      case 69: gl.invalidateSubFramebuffer(number(), list(number), integer(), integer(), number(), number()); break
      case 70: gl.readBuffer(number()); break
      case 71: gl.renderbufferStorageMultisample(number(), number(), number(), number(), number()); break
      case 72: gl.texStorage2D(number(), number(), number(), number(), number()); break
      case 73: gl.texStorage3D(number(), number(), number(), number(), number(), number()); break
      case 74: gl.texImage3D(number(), integer(), integer(), number(), number(), number(), integer(), number(), number(), reader.data()); break
      case 75: gl.texSubImage3D(number(), integer(), integer(), integer(), integer(), number(), number(), number(), number(), number(), reader.data()); break
      case 76: gl.copyTexSubImage3D(number(), integer(), integer(), integer(), integer(), integer(), integer(), number(), number()); break
      case 77: gl.compressedTexImage3D(number(), integer(), number(), number(), number(), number(), integer(), reader.data()); break
      case 78: gl.compressedTexSubImage3D(number(), integer(), integer(), integer(), integer(), number(), number(), number(), number(), reader.data()); break
      case 79: gl.uniform1ui(location(), number()); break
      case 80: gl.uniform2ui(location(), number(), number()); break
      case 81: gl.uniform3ui(location(), number(), number(), number()); break
      case 82: gl.uniform4ui(location(), number(), number(), number(), number()); break
      case 83: gl.uniform1uiv(location(), list(number)); break
      case 84: gl.uniform2uiv(location(), list(number)); break
      case 85: gl.uniform3uiv(location(), list(number)); break
      case 86: gl.uniform4uiv(location(), list(number)); break
      case 87: gl.uniformMatrix3x2fv(location(), flag(), floatArray(reader)); break
      case 88: gl.uniformMatrix4x2fv(location(), flag(), floatArray(reader)); break
      case 89: gl.uniformMatrix2x3fv(location(), flag(), floatArray(reader)); break
      case 90: gl.uniformMatrix4x3fv(location(), flag(), floatArray(reader)); break
      case 91: gl.uniformMatrix2x4fv(location(), flag(), floatArray(reader)); break
      case 92: gl.uniformMatrix3x4fv(location(), flag(), floatArray(reader)); break
      case 93: gl.vertexAttribI4i(number(), integer(), integer(), integer(), integer()); break
      case 94: gl.vertexAttribI4iv(number(), list(integer)); break
      case 95: gl.vertexAttribI4ui(number(), number(), number(), number(), number()); break
      case 96: gl.vertexAttribI4uiv(number(), list(number)); break
      case 97: gl.vertexAttribIPointer(number(), integer(), number(), number(), number()); break
      case 98: gl.drawElementsInstanced(number(), number(), number(), number(), number()); break
      case 99: gl.drawRangeElements(number(), number(), number(), number(), number(), number()); break
      case 100: gl.drawBuffers(list(number)); break
      case 101: gl.clearBufferfv(number(), integer(), floatArray(reader)); break
      case 102: gl.clearBufferiv(number(), integer(), list(integer)); break
      case 103: gl.clearBufferuiv(number(), integer(), list(number)); break
      case 104: gl.clearBufferfi(number(), integer(), single(), integer()); break
      case 105: create(state.queries, () => gl.createQuery()); break
      case 106: remove(state.queries, value => gl.deleteQuery(value)); break
      case 107: gl.beginQuery(number(), lookup(state.queries)); break
      case 108: gl.endQuery(number()); break
      case 109: create(state.samplers, () => gl.createSampler()); break
      case 110: remove(state.samplers, value => gl.deleteSampler(value)); break
      case 111: gl.bindSampler(number(), flag() ? lookup(state.samplers) : null); break
      case 112: gl.samplerParameteri(lookup(state.samplers), number(), integer()); break
      case 113: gl.samplerParameterf(lookup(state.samplers), number(), single()); break
      case 114: create(state.syncs, () => gl.fenceSync(number(), number())); break
      case 115: remove(state.syncs, value => gl.deleteSync(value)); break
      case 116: gl.waitSync(lookup(state.syncs), number(), double()); break
      case 117: create(state.feedbacks, () => gl.createTransformFeedback()); break
      case 118: remove(state.feedbacks, value => gl.deleteTransformFeedback(value)); break
      case 119: gl.bindTransformFeedback(number(), flag() ? lookup(state.feedbacks) : null); break
      case 120: gl.beginTransformFeedback(number()); break
      case 121: gl.endTransformFeedback(); break
      case 122: gl.transformFeedbackVaryings(lookup(state.programs), list(text), number()); break
      case 123: gl.pauseTransformFeedback(); break
      case 124: gl.resumeTransformFeedback(); break
      case 125: gl.bindBufferBase(number(), number(), flag() ? lookup(state.buffers) : null); break
      case 126: gl.bindBufferRange(number(), number(), flag() ? lookup(state.buffers) : null, number(), number()); break
      case 127: gl.uniformBlockBinding(lookup(state.programs), number(), number()); break
      case 128: create(state.programs, () => gl.createProgram()); break
      case 129: create(state.textures, () => gl.createTexture()); break
      case 130: create(state.buffers, () => gl.createBuffer()); break
      case 131: create(state.framebuffers, () => gl.createFramebuffer()); break
      case 132: create(state.arrays, () => gl.createVertexArray()); break
      case 133: gl.bindBuffer(number(), flag() ? lookup(state.buffers) : null); break
      case 134: gl.bindTexture(number(), flag() ? lookup(state.textures) : null); break
      case 135: gl.bindFramebuffer(number(), flag() ? lookup(state.framebuffers) : null); break
      case 136: gl.bufferData(number(), number(), number()); break
      case 137: gl.shaderSource(lookup(state.shaders), text()); break
      case 138: gl.compileShader(lookup(state.shaders)); break
      case 139: gl.linkProgram(lookup(state.programs)); break
      case 140: gl.texParameteri(number(), number(), integer()); break
      case 141: gl.clear(number()); break
      case 142: gl.clearColor(single(), single(), single(), single()); break
      case 143: gl.enable(number()); break
      case 144: gl.disable(number()); break
      case 145: gl.blendFunc(number(), number()); break
      case 146: gl.viewport(integer(), integer(), number(), number()); break
      case 147: gl.scissor(integer(), integer(), number(), number()); break
      default: throw invalid
    }
  }
  function glValue(state, value) {
    if (value === state.gl.canvas) return [unsigned(7), ...field("canvas"), unsigned(mount.identities.get(value))]
    if (value === null) return [unsigned(0)]
    if (typeof value === 'boolean') return [unsigned(1), unsigned(+value)]
    if (typeof value === 'number') return [unsigned(2), doubles(value)]
    if (typeof value === 'string') return [unsigned(3), ...field(value)]
    if (value instanceof Uint8Array) return [unsigned(6), ...field(value)]
    if (Array.isArray(value) || ArrayBuffer.isView(value)) {
      if (value.length > 16384) return tooLarge
      if (typeof value[0] === 'string') return [unsigned(5), unsigned(value.length), ...value.flatMap(field)]
      return [unsigned(4), unsigned(value.length), doubles(...value)]
    }
    for (const [kind, table] of Object.entries(state)) {
      if (!(table instanceof Map)) continue
      for (const [id, resource] of table) {
        if (resource === value) return [unsigned(7), ...field(kind), unsigned(id)]
      }
    }
    if (value instanceof WebGLActiveInfo) value = { name: value.name, type: value.type, size: value.size }
    if (value instanceof WebGLShaderPrecisionFormat) value = { rangeMin: value.rangeMin, rangeMax: value.rangeMax, precision: value.precision }
    return [unsigned(8), ...field(JSON.stringify(value))]
  }
  host.web_gl_gl_query = operation(reader => {
    const state = graphicsContext(reader, true)
    const value = glOperation(state, reader, true)
    if (state.gl.getError() !== state.gl.NO_ERROR) return invalid
    return glValue(state, value)
  })
