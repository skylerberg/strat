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
      if (!/^[A-Z][A-Z0-9_x]*$/.test(name) || typeof gl[name] !== 'number') throw invalid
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
      switch (command) {
        case $$webglInspection.DrawingBufferWidth$$: return property(gl.drawingBufferWidth)
        case $$webglInspection.DrawingBufferHeight$$: return property(gl.drawingBufferHeight)
        case $$webglInspection.DrawingBufferFormat$$: return property(gl.drawingBufferFormat)
        case $$webglInspection.DrawingBufferColorSpace$$: return property(gl.drawingBufferColorSpace)
        case $$webglInspection.UnpackColorSpace$$: return property(gl.unpackColorSpace)
        case $$webglInspection.GetContextAttributes$$: return gl.getContextAttributes()
        case $$webglInspection.IsContextLost$$: return gl.isContextLost()
        case $$webglInspection.GetSupportedExtensions$$: return gl.getSupportedExtensions()
        case $$webglInspection.GetExtension$$: return !!gl.getExtension(text())
        case $$webglInspection.CheckFramebufferStatus$$: return gl.checkFramebufferStatus(number())
        case $$webglInspection.GetActiveAttrib$$: return gl.getActiveAttrib(lookup(state.programs), number())
        case $$webglInspection.GetActiveUniform$$: return gl.getActiveUniform(lookup(state.programs), number())
        case $$webglInspection.GetAttachedShaders$$: return (gl.getAttachedShaders(lookup(state.programs)) ?? []).map(shader => identifier(state.shaders, shader))
        case $$webglInspection.GetAttribLocation$$: return gl.getAttribLocation(lookup(state.programs), text())
        case $$webglInspection.GetBufferParameter$$: return gl.getBufferParameter(number(), number())
        case $$webglInspection.GetParameter$$: return gl.getParameter(number())
        case $$webglInspection.GetError$$: return gl.getError()
        case $$webglInspection.GetFramebufferAttachmentParameter$$: return gl.getFramebufferAttachmentParameter(number(), number(), number())
        case $$webglInspection.GetProgramParameter$$: return gl.getProgramParameter(lookup(state.programs), number())
        case $$webglInspection.GetProgramInfoLog$$: return gl.getProgramInfoLog(lookup(state.programs))
        case $$webglInspection.GetRenderbufferParameter$$: return gl.getRenderbufferParameter(number(), number())
        case $$webglInspection.GetShaderParameter$$: return gl.getShaderParameter(lookup(state.shaders), number())
        case $$webglInspection.GetShaderPrecisionFormat$$: return gl.getShaderPrecisionFormat(number(), number())
        case $$webglInspection.GetShaderInfoLog$$: return gl.getShaderInfoLog(lookup(state.shaders))
        case $$webglInspection.GetShaderSource$$: return gl.getShaderSource(lookup(state.shaders))
        case $$webglInspection.GetTexParameter$$: return gl.getTexParameter(number(), number())
        case $$webglInspection.GetUniform$$: return gl.getUniform(state.current, location())
        case $$webglInspection.GetUniformLocation$$: return gl.getUniformLocation(lookup(state.programs), text()) !== null
        case $$webglInspection.GetVertexAttrib$$: return gl.getVertexAttrib(number(), number())
        case $$webglInspection.GetVertexAttribOffset$$: return gl.getVertexAttribOffset(number(), number())
        case $$webglInspection.IsBuffer$$: return gl.isBuffer(state.buffers.get(number()) ?? null)
        case $$webglInspection.IsEnabled$$: return gl.isEnabled(number())
        case $$webglInspection.IsFramebuffer$$: return gl.isFramebuffer(state.framebuffers.get(number()) ?? null)
        case $$webglInspection.IsProgram$$: return gl.isProgram(state.programs.get(number()) ?? null)
        case $$webglInspection.IsRenderbuffer$$: return gl.isRenderbuffer(state.renderbuffers.get(number()) ?? null)
        case $$webglInspection.IsShader$$: return gl.isShader(state.shaders.get(number()) ?? null)
        case $$webglInspection.IsTexture$$: return gl.isTexture(state.textures.get(number()) ?? null)
        case $$webglInspection.Constant$$: return constant(text())
        case $$webglInspection.Canvas$$: return gl.canvas
      }
      if (state.version !== 'webgl2') throw unsupported
      switch (command) {
        case $$webglInspection.GetBufferSubData$$: return bufferBytes(number(), number(), number())
        case $$webglInspection.GetInternalformatParameter$$: return gl.getInternalformatParameter(number(), number(), number())
        case $$webglInspection.GetFragDataLocation$$: return gl.getFragDataLocation(lookup(state.programs), text())
        case $$webglInspection.IsQuery$$: return gl.isQuery(state.queries.get(number()) ?? null)
        case $$webglInspection.GetQuery$$: return gl.getQuery(number(), number())
        case $$webglInspection.GetQueryParameter$$: return gl.getQueryParameter(lookup(state.queries), number())
        case $$webglInspection.IsSampler$$: return gl.isSampler(state.samplers.get(number()) ?? null)
        case $$webglInspection.GetSamplerParameter$$: return gl.getSamplerParameter(lookup(state.samplers), number())
        case $$webglInspection.IsSync$$: return gl.isSync(state.syncs.get(number()) ?? null)
        case $$webglInspection.ClientWaitSync$$: return gl.clientWaitSync(lookup(state.syncs), number(), double())
        case $$webglInspection.GetSyncParameter$$: return gl.getSyncParameter(lookup(state.syncs), number())
        case $$webglInspection.IsTransformFeedback$$: return gl.isTransformFeedback(state.feedbacks.get(number()) ?? null)
        case $$webglInspection.GetTransformFeedbackVarying$$: return gl.getTransformFeedbackVarying(lookup(state.programs), number())
        case $$webglInspection.GetIndexedParameter$$: return gl.getIndexedParameter(number(), number())
        case $$webglInspection.GetUniformIndices$$: return gl.getUniformIndices(lookup(state.programs), list(text))
        case $$webglInspection.GetActiveUniforms$$: return gl.getActiveUniforms(lookup(state.programs), list(number), number())
        case $$webglInspection.GetUniformBlockIndex$$: return gl.getUniformBlockIndex(lookup(state.programs), text())
        case $$webglInspection.GetActiveUniformBlockParameter$$: return gl.getActiveUniformBlockParameter(lookup(state.programs), number(), number())
        case $$webglInspection.GetActiveUniformBlockName$$: return gl.getActiveUniformBlockName(lookup(state.programs), number())
        case $$webglInspection.IsVertexArray$$: return gl.isVertexArray(state.arrays.get(number()) ?? null)
        default: throw invalid
      }
    }
    switch (command) {
      case $$webglAction.DrawingBufferStorage$$: if (!gl.drawingBufferStorage) throw unsupported; gl.drawingBufferStorage(number(), number(), number()); break
      case $$webglAction.AttachShader$$: gl.attachShader(lookup(state.programs), lookup(state.shaders)); break
      case $$webglAction.BindAttribLocation$$: gl.bindAttribLocation(lookup(state.programs), number(), text()); break
      case $$webglAction.BindRenderbuffer$$: gl.bindRenderbuffer(number(), flag() ? lookup(state.renderbuffers) : null); break
      case $$webglAction.BlendColor$$: gl.blendColor(single(), single(), single(), single()); break
      case $$webglAction.BlendEquation$$: gl.blendEquation(number()); break
      case $$webglAction.BlendEquationSeparate$$: gl.blendEquationSeparate(number(), number()); break
      case $$webglAction.BlendFuncSeparate$$: gl.blendFuncSeparate(number(), number(), number(), number()); break
      case $$webglAction.ClearDepth$$: gl.clearDepth(single()); break
      case $$webglAction.ClearStencil$$: gl.clearStencil(integer()); break
      case $$webglAction.ColorMask$$: gl.colorMask(flag(), flag(), flag(), flag()); break
      case $$webglAction.CopyTexImage2D$$: gl.copyTexImage2D(number(), integer(), number(), integer(), integer(), number(), number(), integer()); break
      case $$webglAction.CopyTexSubImage2D$$: gl.copyTexSubImage2D(number(), integer(), integer(), integer(), integer(), integer(), number(), number()); break
      case $$webglAction.CreateRenderbuffer$$: create(state.renderbuffers, () => gl.createRenderbuffer()); break
      case $$webglAction.CreateShader$$: create(state.shaders, () => gl.createShader(number())); break
      case $$webglAction.CullFace$$: gl.cullFace(number()); break
      case $$webglAction.DeleteRenderbuffer$$: remove(state.renderbuffers, value => gl.deleteRenderbuffer(value)); break
      case $$webglAction.DeleteShader$$: remove(state.shaders, value => gl.deleteShader(value)); break
      case $$webglAction.DepthFunc$$: gl.depthFunc(number()); break
      case $$webglAction.DepthMask$$: gl.depthMask(flag()); break
      case $$webglAction.DepthRange$$: gl.depthRange(single(), single()); break
      case $$webglAction.DetachShader$$: gl.detachShader(lookup(state.programs), lookup(state.shaders)); break
      case $$webglAction.DisableVertexAttribArray$$: gl.disableVertexAttribArray(number()); break
      case $$webglAction.Finish$$: gl.finish(); break
      case $$webglAction.Flush$$: gl.flush(); break
      case $$webglAction.FramebufferRenderbuffer$$: gl.framebufferRenderbuffer(number(), number(), number(), flag() ? lookup(state.renderbuffers) : null); break
      case $$webglAction.FrontFace$$: gl.frontFace(number()); break
      case $$webglAction.GenerateMipmap$$: gl.generateMipmap(number()); break
      case $$webglAction.Hint$$: gl.hint(number(), number()); break
      case $$webglAction.LineWidth$$: gl.lineWidth(single()); break
      case $$webglAction.PixelStorei$$: gl.pixelStorei(number(), integer()); break
      case $$webglAction.PolygonOffset$$: gl.polygonOffset(single(), single()); break
      case $$webglAction.RenderbufferStorage$$: gl.renderbufferStorage(number(), number(), number(), number()); break
      case $$webglAction.SampleCoverage$$: gl.sampleCoverage(single(), flag()); break
      case $$webglAction.StencilFunc$$: gl.stencilFunc(number(), integer(), number()); break
      case $$webglAction.StencilFuncSeparate$$: gl.stencilFuncSeparate(number(), number(), integer(), number()); break
      case $$webglAction.StencilMask$$: gl.stencilMask(number()); break
      case $$webglAction.StencilMaskSeparate$$: gl.stencilMaskSeparate(number(), number()); break
      case $$webglAction.StencilOp$$: gl.stencilOp(number(), number(), number()); break
      case $$webglAction.StencilOpSeparate$$: gl.stencilOpSeparate(number(), number(), number(), number()); break
      case $$webglAction.TexParameterf$$: gl.texParameterf(number(), number(), single()); break
      case $$webglAction.Uniform2i$$: gl.uniform2i(location(), integer(), integer()); break
      case $$webglAction.Uniform3i$$: gl.uniform3i(location(), integer(), integer(), integer()); break
      case $$webglAction.Uniform4i$$: gl.uniform4i(location(), integer(), integer(), integer(), integer()); break
      case $$webglAction.ValidateProgram$$: gl.validateProgram(lookup(state.programs)); break
      case $$webglAction.VertexAttrib1f$$: gl.vertexAttrib1f(number(), single()); break
      case $$webglAction.VertexAttrib2f$$: gl.vertexAttrib2f(number(), single(), single()); break
      case $$webglAction.VertexAttrib3f$$: gl.vertexAttrib3f(number(), single(), single(), single()); break
      case $$webglAction.VertexAttrib4f$$: gl.vertexAttrib4f(number(), single(), single(), single(), single()); break
      case $$webglAction.VertexAttrib1fv$$: gl.vertexAttrib1fv(number(), floatArray(reader)); break
      case $$webglAction.VertexAttrib2fv$$: gl.vertexAttrib2fv(number(), floatArray(reader)); break
      case $$webglAction.VertexAttrib3fv$$: gl.vertexAttrib3fv(number(), floatArray(reader)); break
      case $$webglAction.VertexAttrib4fv$$: gl.vertexAttrib4fv(number(), floatArray(reader)); break
      case $$webglAction.BufferSubData$$: gl.bufferSubData(number(), number(), reader.data()); break
      case $$webglAction.CompressedTexImage2D$$: gl.compressedTexImage2D(number(), integer(), number(), number(), number(), integer(), reader.data()); break
      case $$webglAction.CompressedTexSubImage2D$$: gl.compressedTexSubImage2D(number(), integer(), integer(), integer(), number(), number(), number(), reader.data()); break
      case $$webglAction.TexSubImage2D$$: gl.texSubImage2D(number(), integer(), integer(), integer(), number(), number(), number(), number(), reader.data()); break
      case $$webglAction.Uniform1fv$$: gl.uniform1fv(location(), floatArray(reader)); break
      case $$webglAction.Uniform2fv$$: gl.uniform2fv(location(), floatArray(reader)); break
      case $$webglAction.Uniform3fv$$: gl.uniform3fv(location(), floatArray(reader)); break
      case $$webglAction.Uniform4fv$$: gl.uniform4fv(location(), floatArray(reader)); break
      case $$webglAction.Uniform1iv$$: gl.uniform1iv(location(), list(integer)); break
      case $$webglAction.Uniform2iv$$: gl.uniform2iv(location(), list(integer)); break
      case $$webglAction.Uniform3iv$$: gl.uniform3iv(location(), list(integer)); break
      case $$webglAction.Uniform4iv$$: gl.uniform4iv(location(), list(integer)); break
      case $$webglAction.CreateProgram$$: create(state.programs, () => gl.createProgram()); break
      case $$webglAction.CreateTexture$$: create(state.textures, () => gl.createTexture()); break
      case $$webglAction.CreateBuffer$$: create(state.buffers, () => gl.createBuffer()); break
      case $$webglAction.CreateFramebuffer$$: create(state.framebuffers, () => gl.createFramebuffer()); break
      case $$webglAction.BindBuffer$$: gl.bindBuffer(number(), flag() ? lookup(state.buffers) : null); break
      case $$webglAction.BindTexture$$: gl.bindTexture(number(), flag() ? lookup(state.textures) : null); break
      case $$webglAction.BindFramebuffer$$: gl.bindFramebuffer(number(), flag() ? lookup(state.framebuffers) : null); break
      case $$webglAction.Allocate$$: gl.bufferData(number(), number(), number()); break
      case $$webglAction.ShaderSource$$: gl.shaderSource(lookup(state.shaders), text()); break
      case $$webglAction.CompileShader$$: gl.compileShader(lookup(state.shaders)); break
      case $$webglAction.LinkProgram$$: gl.linkProgram(lookup(state.programs)); break
      case $$webglAction.TexParameteri$$: gl.texParameteri(number(), number(), integer()); break
      case $$webglAction.Clear$$: gl.clear(number()); break
      case $$webglAction.ClearColor$$: gl.clearColor(single(), single(), single(), single()); break
      case $$webglAction.Enable$$: gl.enable(number()); break
      case $$webglAction.Disable$$: gl.disable(number()); break
      case $$webglAction.BlendFunc$$: gl.blendFunc(number(), number()); break
      case $$webglAction.Viewport$$: gl.viewport(integer(), integer(), number(), number()); break
      case $$webglAction.Scissor$$: gl.scissor(integer(), integer(), number(), number()); break
      default: return applyWebGL2()
    }
    function applyWebGL2() {
      if (state.version !== 'webgl2') throw unsupported
      switch (command) {
        case $$webglAction.CreateVertexArray$$: create(state.arrays, () => gl.createVertexArray()); break
        case $$webglAction.CopyBufferSubData$$: gl.copyBufferSubData(number(), number(), number(), number(), number()); break
        case $$webglAction.BlitFramebuffer$$: gl.blitFramebuffer(integer(), integer(), integer(), integer(), integer(), integer(), integer(), integer(), number(), number()); break
        case $$webglAction.FramebufferTextureLayer$$: gl.framebufferTextureLayer(number(), number(), flag() ? lookup(state.textures) : null, integer(), integer()); break
        case $$webglAction.InvalidateFramebuffer$$: gl.invalidateFramebuffer(number(), list(number)); break
        case $$webglAction.InvalidateSubFramebuffer$$: gl.invalidateSubFramebuffer(number(), list(number), integer(), integer(), number(), number()); break
        case $$webglAction.ReadBuffer$$: gl.readBuffer(number()); break
        case $$webglAction.RenderbufferStorageMultisample$$: gl.renderbufferStorageMultisample(number(), number(), number(), number(), number()); break
        case $$webglAction.TexStorage2D$$: gl.texStorage2D(number(), number(), number(), number(), number()); break
        case $$webglAction.TexStorage3D$$: gl.texStorage3D(number(), number(), number(), number(), number(), number()); break
        case $$webglAction.TexImage3D$$: gl.texImage3D(number(), integer(), integer(), number(), number(), number(), integer(), number(), number(), reader.data()); break
        case $$webglAction.TexSubImage3D$$: gl.texSubImage3D(number(), integer(), integer(), integer(), integer(), number(), number(), number(), number(), number(), reader.data()); break
        case $$webglAction.CopyTexSubImage3D$$: gl.copyTexSubImage3D(number(), integer(), integer(), integer(), integer(), integer(), integer(), number(), number()); break
        case $$webglAction.CompressedTexImage3D$$: gl.compressedTexImage3D(number(), integer(), number(), number(), number(), number(), integer(), reader.data()); break
        case $$webglAction.CompressedTexSubImage3D$$: gl.compressedTexSubImage3D(number(), integer(), integer(), integer(), integer(), number(), number(), number(), number(), reader.data()); break
        case $$webglAction.Uniform1ui$$: gl.uniform1ui(location(), number()); break
        case $$webglAction.Uniform2ui$$: gl.uniform2ui(location(), number(), number()); break
        case $$webglAction.Uniform3ui$$: gl.uniform3ui(location(), number(), number(), number()); break
        case $$webglAction.Uniform4ui$$: gl.uniform4ui(location(), number(), number(), number(), number()); break
        case $$webglAction.Uniform1uiv$$: gl.uniform1uiv(location(), list(number)); break
        case $$webglAction.Uniform2uiv$$: gl.uniform2uiv(location(), list(number)); break
        case $$webglAction.Uniform3uiv$$: gl.uniform3uiv(location(), list(number)); break
        case $$webglAction.Uniform4uiv$$: gl.uniform4uiv(location(), list(number)); break
        case $$webglAction.UniformMatrix3x2fv$$: gl.uniformMatrix3x2fv(location(), flag(), floatArray(reader)); break
        case $$webglAction.UniformMatrix4x2fv$$: gl.uniformMatrix4x2fv(location(), flag(), floatArray(reader)); break
        case $$webglAction.UniformMatrix2x3fv$$: gl.uniformMatrix2x3fv(location(), flag(), floatArray(reader)); break
        case $$webglAction.UniformMatrix4x3fv$$: gl.uniformMatrix4x3fv(location(), flag(), floatArray(reader)); break
        case $$webglAction.UniformMatrix2x4fv$$: gl.uniformMatrix2x4fv(location(), flag(), floatArray(reader)); break
        case $$webglAction.UniformMatrix3x4fv$$: gl.uniformMatrix3x4fv(location(), flag(), floatArray(reader)); break
        case $$webglAction.VertexAttribI4i$$: gl.vertexAttribI4i(number(), integer(), integer(), integer(), integer()); break
        case $$webglAction.VertexAttribI4iv$$: gl.vertexAttribI4iv(number(), list(integer)); break
        case $$webglAction.VertexAttribI4ui$$: gl.vertexAttribI4ui(number(), number(), number(), number(), number()); break
        case $$webglAction.VertexAttribI4uiv$$: gl.vertexAttribI4uiv(number(), list(number)); break
        case $$webglAction.VertexAttribIPointer$$: gl.vertexAttribIPointer(number(), integer(), number(), number(), number()); break
        case $$webglAction.DrawElementsInstanced$$: gl.drawElementsInstanced(number(), number(), number(), number(), number()); break
        case $$webglAction.DrawRangeElements$$: gl.drawRangeElements(number(), number(), number(), number(), number(), number()); break
        case $$webglAction.DrawBuffers$$: gl.drawBuffers(list(number)); break
        case $$webglAction.ClearBufferfv$$: gl.clearBufferfv(number(), integer(), floatArray(reader)); break
        case $$webglAction.ClearBufferiv$$: gl.clearBufferiv(number(), integer(), list(integer)); break
        case $$webglAction.ClearBufferuiv$$: gl.clearBufferuiv(number(), integer(), list(number)); break
        case $$webglAction.ClearBufferfi$$: gl.clearBufferfi(number(), integer(), single(), integer()); break
        case $$webglAction.CreateQuery$$: create(state.queries, () => gl.createQuery()); break
        case $$webglAction.DeleteQuery$$: remove(state.queries, value => gl.deleteQuery(value)); break
        case $$webglAction.BeginQuery$$: gl.beginQuery(number(), lookup(state.queries)); break
        case $$webglAction.EndQuery$$: gl.endQuery(number()); break
        case $$webglAction.CreateSampler$$: create(state.samplers, () => gl.createSampler()); break
        case $$webglAction.DeleteSampler$$: remove(state.samplers, value => gl.deleteSampler(value)); break
        case $$webglAction.BindSampler$$: gl.bindSampler(number(), flag() ? lookup(state.samplers) : null); break
        case $$webglAction.SamplerParameteri$$: gl.samplerParameteri(lookup(state.samplers), number(), integer()); break
        case $$webglAction.SamplerParameterf$$: gl.samplerParameterf(lookup(state.samplers), number(), single()); break
        case $$webglAction.FenceSync$$: create(state.syncs, () => gl.fenceSync(number(), number())); break
        case $$webglAction.DeleteSync$$: remove(state.syncs, value => gl.deleteSync(value)); break
        case $$webglAction.WaitSync$$: gl.waitSync(lookup(state.syncs), number(), double()); break
        case $$webglAction.CreateTransformFeedback$$: create(state.feedbacks, () => gl.createTransformFeedback()); break
        case $$webglAction.DeleteTransformFeedback$$: remove(state.feedbacks, value => gl.deleteTransformFeedback(value)); break
        case $$webglAction.BindTransformFeedback$$: gl.bindTransformFeedback(number(), flag() ? lookup(state.feedbacks) : null); break
        case $$webglAction.BeginTransformFeedback$$: gl.beginTransformFeedback(number()); break
        case $$webglAction.EndTransformFeedback$$: gl.endTransformFeedback(); break
        case $$webglAction.TransformFeedbackVaryings$$: gl.transformFeedbackVaryings(lookup(state.programs), list(text), number()); break
        case $$webglAction.PauseTransformFeedback$$: gl.pauseTransformFeedback(); break
        case $$webglAction.ResumeTransformFeedback$$: gl.resumeTransformFeedback(); break
        case $$webglAction.BindBufferBase$$: gl.bindBufferBase(number(), number(), flag() ? lookup(state.buffers) : null); break
        case $$webglAction.BindBufferRange$$: gl.bindBufferRange(number(), number(), flag() ? lookup(state.buffers) : null, number(), number()); break
        case $$webglAction.UniformBlockBinding$$: gl.uniformBlockBinding(lookup(state.programs), number(), number()); break
        default: throw invalid
      }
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
