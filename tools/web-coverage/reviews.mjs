export const families = {
  WebGPU: 'GPU GPUAdapter GPUDevice GPUQueue GPUCanvasContext GPUObjectBase',
  WebGL: 'WebGLRenderingContext WebGLRenderingContextBase WebGLRenderingContextOverloads WebGL2RenderingContext WebGL2RenderingContextBase WebGL2RenderingContextOverloads',
  WebRTC: 'RTCPeerConnection RTCDataChannel RTCRtpTransceiver',
  WebCodecs: 'VideoEncoder VideoDecoder AudioEncoder AudioDecoder VideoFrame',
  'Web Audio': 'AudioContext BaseAudioContext AudioNode AudioParam AudioScheduledSourceNode',
  WebTransport: 'WebTransport WebTransportBidirectionalStream',
  WebUSB: 'USB USBDevice',
}

export const decisions = []

function partial(owner, names, binding, note) {
  decisions.push({ owner, names, status: 'partial', binding, note })
}

function bound(owner, names, binding, note) {
  decisions.push({ owner, names, status: 'bound', binding, note })
}

function missing(owner, names, note) {
  decisions.push({ owner, names, status: 'missing', note })
}

partial('GPU', 'requestAdapter', 'request_gpu', 'Selects the default adapter and returns only the resulting device.')
partial('GPUAdapter', 'requestDevice', 'request_gpu', 'No device descriptor, feature or limit negotiation.')
bound('GPUDevice', 'destroy', 'close_gpu', 'Destroys the device and invalidates the handle.')
partial('GPUDevice', 'createComputePipelineAsync', 'compute_gpu', 'One compute entry point and one read-write storage buffer.')
partial('GPUDevice', 'createRenderPipelineAsync', 'render_gpu', 'Vertex and fragment stages with a fixed layout.')
partial('GPUCanvasContext', 'configure', 'render_gpu', 'Uses the preferred format on a mounted canvas.')

partial('WebGLRenderingContextBase', 'createBuffer bindBuffer deleteBuffer vertexAttribPointer enableVertexAttribArray', 'render_gl', 'Typed vertex and index buffers, named float attributes and automatic enable.')
partial('WebGLRenderingContextBase', 'createTexture deleteTexture activeTexture bindTexture texParameteri', 'render_gl', 'Managed texture IDs and raw texture parameters. Upload accepts RGBA bytes.')
partial('WebGLRenderingContextBase', 'createFramebuffer bindFramebuffer framebufferTexture2D deleteFramebuffer', 'render_gl', 'One color texture attachment.')
partial('WebGLRenderingContextBase', 'uniform1f uniform2f uniform3f uniform4f uniform1i', 'render_gl', 'Uniform lookup by name on the current program.')
partial('WebGLRenderingContextBase', 'drawArrays drawElements', 'render_gl', 'Unsigned ranges, with UInt16 indices for indexed drawing.')
for (const owner of ['WebGLRenderingContextOverloads', 'WebGL2RenderingContextOverloads']) {
  partial(owner, 'bufferData', 'render_gl', 'Float32 vertices and UInt16 indices only.')
  partial(owner, 'texImage2D', 'render_gl', 'RGBA byte uploads at level zero.')
  partial(owner, 'uniformMatrix2fv uniformMatrix3fv uniformMatrix4fv', 'render_gl', 'One square matrix, no transpose.')
  partial(owner, 'readPixels', 'gl_pixels', 'Bounded RGBA byte readback.')
}
partial('WebGL2RenderingContextBase', 'createVertexArray bindVertexArray deleteVertexArray', 'render_gl', 'Binding an unused ID creates the array.')
bound('WebGL2RenderingContextBase', 'vertexAttribDivisor', 'render_gl', 'Divisor accepts a location and divisor.')
partial('WebGL2RenderingContextBase', 'drawArraysInstanced', 'render_gl', 'Non-indexed instancing with unsigned ranges.')

partial('RTCPeerConnection', 'constructor', 'open_peer', 'ICE server URLs only.')
partial('RTCPeerConnection', 'setRemoteDescription', 'remote_description', 'Offer or answer SDP only.')
partial('RTCPeerConnection', 'addTrack', 'publish_tracks', 'Publishes all tracks of a managed capture without exposing senders.')
bound('RTCPeerConnection', 'close', 'close_peer', 'Closes the peer and its associated channels.')
partial('RTCDataChannel', 'send', 'post', 'Bounded byte messages, no text or Blob overloads.')
partial('RTCDataChannel', '@message @close @error', 'next_message', 'A byte queue with terminal errors replaces the DOM event objects.')
bound('RTCDataChannel', 'close', 'close_port', 'Closes the underlying data channel.')


partial('AudioContext', 'constructor', 'open_audio', 'Default context options.')
bound('AudioContext', 'resume suspend', 'run_audio', 'The running flag chooses the operation and awaits completion.')
partial('AudioContext', 'close', 'close_audio', 'Initiates close without returning its promise.')
partial('AudioContext', 'createMediaStreamDestination', 'record_audio', 'The destination feeds a recorder directly.')
bound('BaseAudioContext', 'currentTime', 'audio_time', 'Returns seconds on the context clock.')
partial('BaseAudioContext', 'destination', 'audio_command', 'The speakers ID selects the destination. No destination properties.')
partial('BaseAudioContext', 'audioWorklet', 'load_worklet', 'Host-approved modules only.')
partial('BaseAudioContext', 'decodeAudioData', 'decode_audio', 'Stores a decoded clip by ID and returns duration.')
partial('BaseAudioContext', 'createBiquadFilter createBufferSource createGain createOscillator createStereoPanner', 'audio_command', 'A command allocates the node. Controls are a subset of native node properties.')
partial('AudioParam', 'setValueAtTime linearRampToValueAtTime cancelScheduledValues', 'audio_command', 'Available on the parameters in AudioParameter.')
bound('AudioScheduledSourceNode', 'start stop', 'audio_command', 'Schedules a supported source at the specified context time.')

partial('WebTransport', 'constructor ready', 'open_transport', 'Opening awaits readiness with default options.')
partial('WebTransport', 'createBidirectionalStream', 'transport_stream', 'Outgoing streams with default options.')
partial('WebTransportBidirectionalStream', 'readable writable', 'transport_stream', 'Adapted to a body and destination with bounded transfers.')

partial('USB', 'requestDevice', 'request_usb', 'A single vendor and product pair.')
partial('USBDevice', 'open selectConfiguration claimInterface', 'request_usb', 'One combined request, open and claim operation.')
partial('USBDevice', 'transferIn', 'usb_read', 'Bounded input. Non-success statuses collapse to Unavailable.')
partial('USBDevice', 'transferOut', 'usb_write', 'Bounded output. Non-success statuses collapse to Unavailable.')
partial('USBDevice', 'close', 'close_device', 'Initiates close and releases the handle without reporting close errors.')

{
  const reason = "The GPU helpers own the pipeline and resources. The caller has no independent access to this member."
  missing('GPU', 'getPreferredCanvasFormat wgslLanguageFeatures', reason)
  missing('GPUAdapter', 'features limits info', reason)
  missing('GPUDevice', 'features limits adapterInfo queue createBuffer createTexture createSampler importExternalTexture', reason)
  missing('GPUDevice', 'createBindGroupLayout createPipelineLayout createBindGroup createShaderModule createComputePipeline', reason)
  missing('GPUDevice', 'createRenderPipeline createCommandEncoder createRenderBundleEncoder createQuerySet lost', reason)
  missing('GPUDevice', 'pushErrorScope popErrorScope onuncapturederror @uncapturederror', reason)
  missing('GPUQueue', 'submit onSubmittedWorkDone writeBuffer writeTexture copyExternalImageToTexture', reason)
  missing('GPUCanvasContext', 'canvas unconfigure getConfiguration getCurrentTexture', reason)
  missing('GPUObjectBase', 'label', reason)
}

{
  const reason = "The peer and negotiated port bindings expose neither this control nor this notification."
  missing('RTCPeerConnection', 'startDiagnosticLogging stopDiagnosticLogging cancelDiagnosticLogging setIdentityProvider', reason)
  missing('RTCPeerConnection', 'getIdentityAssertion peerIdentity idpLoginUrl idpErrorInfo', reason)
  missing('RTCPeerConnection', 'onnegotiationneeded', reason)
  missing('RTCPeerConnection', 'onicecandidate onicecandidateerror onsignalingstatechange oniceconnectionstatechange', reason)
  missing('RTCPeerConnection', 'onicegatheringstatechange onconnectionstatechange generateCertificate', reason)
  missing('RTCPeerConnection', 'ontrack sctp ondatachannel', reason)
  missing('RTCDataChannel', 'priority', reason)
  missing('RTCDataChannel', 'onopen onbufferedamountlow onerror onclosing onclose', reason)
  missing('RTCDataChannel', 'onmessage binaryType', reason)
  missing('RTCRtpTransceiver', 'getHeaderExtensionsToNegotiate setHeaderExtensionsToNegotiate getNegotiatedHeaderExtensions', reason)
}

{
  const reason = "No independent property binding for this member."
  missing('VideoEncoder', 'ondequeue', reason)
  missing('VideoDecoder', 'ondequeue', reason)
  missing('AudioEncoder', 'ondequeue', reason)
  missing('AudioDecoder', 'ondequeue', reason)
  missing('VideoFrame', 'colorSpace metadata', reason)
}

{
  const reason = "The audio graph command set does not expose this member."
  missing('AudioContext', 'onsinkchange onerror playbackStats', reason)
  missing('AudioContext', 'createMediaElementSource createMediaStreamSource createMediaStreamTrackSource', reason)
  missing('BaseAudioContext', 'listener onstatechange', reason)
  missing('BaseAudioContext', 'createScriptProcessor', reason)
  missing('AudioNode', 'context', reason)
  missing('AudioScheduledSourceNode', 'onended', reason)
}

{
  const reason = "The transport binding has no public operation for this setting or feature."
  missing('WebTransport', 'exportKeyingMaterial', reason)
  missing('WebTransport', 'anticipatedConcurrentIncomingUnidirectionalStreams anticipatedConcurrentIncomingBidirectionalStreams', reason)
  missing('WebTransport', 'responseHeaders', reason)
  missing('WebTransport', 'createSendGroup supportsReliableOnly', reason)
}

{
  const reason = "The USB provider selects and claims one interface and transfers bytes through endpoints."
  missing('USB', 'onconnect ondisconnect getDevices @connect @disconnect', reason)
  missing('USBDevice', 'usbVersionMajor usbVersionMinor usbVersionSubminor deviceClass deviceSubclass deviceProtocol vendorId', reason)
  missing('USBDevice', 'productId deviceVersionMajor deviceVersionMinor deviceVersionSubminor manufacturerName productName', reason)
  missing('USBDevice', 'serialNumber configuration configurations opened forget releaseInterface selectAlternateInterface', reason)
  missing('USBDevice', 'controlTransferIn controlTransferOut clearHalt isochronousTransferIn isochronousTransferOut reset', reason)
}
partial('WebTransport', 'incomingBidirectionalStreams', 'accept_stream', 'Pull one incoming stream at a time through managed reader and destination handles.')
partial('WebTransport', 'createUnidirectionalStream', 'create_sender', 'Creates a writable stream with default send options.')
partial('WebTransport', 'incomingUnidirectionalStreams', 'accept_body', 'Pull a receive-only body. No raw stream handles.')
partial('WebTransport', 'datagrams', 'send_datagram', 'Send and receive discrete messages with bounded sizes and default queue settings.')
bound('WebTransport', 'close', 'end_transport', 'Accepts a code and UTF-8 reason. Release the handle separately after observing closure.')
bound('WebTransport', 'closed', 'transport_closed', 'Reports the final code and reason or a network error.')
bound('WebTransport', 'draining', 'transport_draining', 'Wait for the session draining signal where implemented.')
partial('WebTransport', 'reliability congestionControl protocol', 'transport_info', 'Snapshot strings with empty values for unavailable browser properties.')
partial('WebTransport', 'getStats', 'transport_stats', 'Reports sent and received bytes, lost packets and smoothed RTT.')
bound('BaseAudioContext', 'sampleRate state', 'audio_info', 'Current sample rate in Hz and context state.')
partial('BaseAudioContext', 'renderQuantumSize', 'audio_info', 'Optional field where supported.')
partial('BaseAudioContext', 'createAnalyser createChannelMerger createChannelSplitter createConstantSource createConvolver createDelay createDynamicsCompressor createIIRFilter createPanner createPeriodicWave createWaveShaper createBuffer', 'audio_command', 'Managed graph nodes and bounded sample buffers. Node-specific settings are a subset.')
partial('BaseAudioContext', '@statechange', 'next_audio', 'Queued state changes after the first poll or wait.')
partial('AudioContext', 'baseLatency outputLatency', 'audio_info', 'Optional latency fields in seconds.')
bound('AudioContext', 'getOutputTimestamp', 'output_time', 'Context and performance clock values.')
partial('AudioContext', 'sinkId', 'audio_sink', 'String ID or None for a non-device sink.')
partial('AudioContext', 'setSinkId', 'set_audio_sink', 'Accepts device IDs only.')
partial('AudioContext', '@sinkchange @error', 'next_audio', 'Queued notifications without original event objects.')
bound('AudioNode', 'numberOfInputs numberOfOutputs', 'node_info', 'Counts for managed nodes.')
partial('AudioNode', 'channelCount channelCountMode channelInterpretation', 'node_info', 'Reads channel configuration.')
partial('AudioNode', 'connect disconnect', 'audio_command', 'Indexed node routing and per-destination disconnect. No AudioParam connection overload.')
partial('AudioParam', 'value automationRate defaultValue minValue maxValue', 'parameter_info', 'Inspect supported parameters and change value and rate with automate.')
partial('AudioParam', 'exponentialRampToValueAtTime setTargetAtTime setValueCurveAtTime cancelAndHoldAtTime', 'automate', 'Automation is limited to parameters selected by AudioParameter.')
partial('AudioScheduledSourceNode', '@ended', 'next_audio', 'An ended notice identifies the managed source.')
partial('AudioEncoder', 'constructor configure', 'open_codec', 'Persistent typed configuration with selected codec options.')
partial('AudioEncoder', 'encode', 'submit_frame', 'Bounded input queue and managed output.')
bound('AudioEncoder', 'state encodeQueueSize', 'codec_info', 'Reports current state and queue depth.')
partial('AudioEncoder', 'isConfigSupported', 'codec_supported', 'Returns the supported flag for the typed configuration.')
partial('AudioEncoder', '@dequeue', 'next_codec', 'Optional coalesced notice.')
bound('AudioEncoder', 'reset', 'reset_codec', 'Discards pending work and unclaimed outputs.')
bound('AudioEncoder', 'close', 'close_codec', 'Explicit release.')
bound('AudioEncoder', 'flush', 'flush_codec', 'Await completion of submitted work.')
partial('AudioDecoder', 'constructor configure', 'open_codec', 'Persistent typed configuration with selected codec options.')
partial('AudioDecoder', 'decode', 'submit_packet', 'Bounded input queue and managed output.')
bound('AudioDecoder', 'state decodeQueueSize', 'codec_info', 'Reports current state and queue depth.')
partial('AudioDecoder', 'isConfigSupported', 'codec_supported', 'Returns the supported flag for the typed configuration.')
partial('AudioDecoder', '@dequeue', 'next_codec', 'Optional coalesced notice.')
bound('AudioDecoder', 'reset', 'reset_codec', 'Discards pending work and unclaimed outputs.')
bound('AudioDecoder', 'close', 'close_codec', 'Explicit release.')
bound('AudioDecoder', 'flush', 'flush_codec', 'Await completion of submitted work.')
partial('VideoEncoder', 'constructor configure', 'open_codec', 'Persistent typed configuration with selected codec options.')
partial('VideoEncoder', 'encode', 'submit_frame', 'Bounded input queue and managed output.')
bound('VideoEncoder', 'state encodeQueueSize', 'codec_info', 'Reports current state and queue depth.')
partial('VideoEncoder', 'isConfigSupported', 'codec_supported', 'Returns the supported flag for the typed configuration.')
partial('VideoEncoder', '@dequeue', 'next_codec', 'Optional coalesced notice.')
bound('VideoEncoder', 'reset', 'reset_codec', 'Discards pending work and unclaimed outputs.')
bound('VideoEncoder', 'close', 'close_codec', 'Explicit release.')
bound('VideoEncoder', 'flush', 'flush_codec', 'Await completion of submitted work.')
partial('VideoDecoder', 'constructor configure', 'open_codec', 'Persistent typed configuration with selected codec options.')
partial('VideoDecoder', 'decode', 'submit_packet', 'Bounded input queue and managed output.')
bound('VideoDecoder', 'state decodeQueueSize', 'codec_info', 'Reports current state and queue depth.')
partial('VideoDecoder', 'isConfigSupported', 'codec_supported', 'Returns the supported flag for the typed configuration.')
partial('VideoDecoder', '@dequeue', 'next_codec', 'Optional coalesced notice.')
bound('VideoDecoder', 'reset', 'reset_codec', 'Discards pending work and unclaimed outputs.')
bound('VideoDecoder', 'close', 'close_codec', 'Explicit release.')
bound('VideoDecoder', 'flush', 'flush_codec', 'Await completion of submitted work.')
partial('VideoFrame', 'constructor', 'video_frame', 'Bitmap input with timestamp and optional duration.')
bound('VideoFrame', 'format codedWidth codedHeight codedRect visibleRect displayWidth displayHeight duration timestamp', 'video_info', 'Metadata snapshot for a managed video frame.')
partial('VideoFrame', 'rotation flip', 'video_info', 'Defaults to identity when unavailable.')
partial('VideoFrame', 'allocationSize copyTo', 'frame_bytes', 'Bounded RGBA output only.')
bound('VideoFrame', 'clone', 'clone_frame', 'Independent frame lifetime.')
bound('VideoFrame', 'close', 'close_frame', 'Explicit release.')
bound('RTCPeerConnection', 'signalingState iceGatheringState iceConnectionState connectionState canTrickleIceCandidates', 'peer_state', 'Current state snapshot with nullable trickle support.')
bound('RTCPeerConnection', 'currentLocalDescription pendingLocalDescription localDescription remoteDescription currentRemoteDescription pendingRemoteDescription', 'peer_description', 'Each slot returns its optional SDP and type.')
partial('RTCPeerConnection', 'addIceCandidate', 'add_candidate', 'Candidate text, media section, username fragment and end-of-candidates.')
bound('RTCPeerConnection', 'restartIce', 'restart_ice', 'Requests ICE restart for the next negotiation.')
partial('RTCPeerConnection', 'getConfiguration', 'ice_servers', 'Read ICE server URLs without credentials.')
partial('RTCPeerConnection', 'setConfiguration', 'set_ice_servers', 'Replace URL list while retaining other options.')
partial('RTCPeerConnection', 'createOffer createAnswer setLocalDescription', 'begin_description', 'Creates and installs local SDP without waiting for gathering.')
partial('RTCPeerConnection', '@track @connectionstatechange @datachannel @icecandidate @icecandidateerror @iceconnectionstatechange @icegatheringstatechange @negotiationneeded @signalingstatechange', 'next_peer', 'Typed event snapshots after first poll or wait.')
partial('RTCPeerConnection', 'getStats', 'peer_stats', 'Whole-peer statistics with typed metadata and JSON detail. No track selector.')
partial('RTCPeerConnection', 'createDataChannel', 'create_channel', 'In-band channels with reliability options and a separate negotiated channel API.')
partial('RTCPeerConnection', 'addTransceiver', 'add_transceiver', 'By media kind and direction only.')
partial('RTCPeerConnection', 'getTransceivers getSenders getReceivers', 'transceivers', 'Transceiver snapshots with track IDs and stable peer-local indexes.')
partial('RTCPeerConnection', 'removeTrack', 'remove_track', 'Removes a sender selected by transceiver.')
bound('RTCRtpTransceiver', 'mid currentDirection', 'transceivers', 'Nullable negotiated media section and direction.')
partial('RTCRtpTransceiver', 'direction', 'set_direction', 'Set one of four active negotiation directions.')
bound('RTCRtpTransceiver', 'stop', 'stop_transceiver', 'Stops the selected managed transceiver.')
partial('RTCRtpTransceiver', 'setCodecPreferences', 'set_codecs', 'Orders supported codecs by MIME type.')
partial('RTCRtpTransceiver', 'sender receiver', 'transceivers', 'Track identifiers only.')
bound('RTCDataChannel', 'label ordered maxPacketLifeTime maxRetransmits protocol negotiated id readyState bufferedAmount', 'channel_info', 'Channel state and options snapshot.')
bound('RTCDataChannel', 'bufferedAmountLowThreshold', 'set_buffer_threshold', 'Read using channel_info and set a byte threshold.')
partial('RTCDataChannel', '@open @closing @bufferedamountlow', 'next_peer', 'Channel state notices on the peer queue.')
partial('WebGLRenderingContextBase', 'drawingBufferStorage attachShader bindAttribLocation bindRenderbuffer copyTexImage2D copyTexSubImage2D', 'render_gl', 'Managed resources and typed arrays with selected overloads.')
partial('WebGLRenderingContextBase', 'createRenderbuffer createShader deleteRenderbuffer deleteShader detachShader framebufferRenderbuffer', 'render_gl', 'Managed resources and typed arrays with selected overloads.')
partial('WebGLRenderingContextBase', 'renderbufferStorage texParameterf uniform2i uniform3i uniform4i validateProgram', 'render_gl', 'Managed resources and typed arrays with selected overloads.')
partial('WebGLRenderingContextBase', 'vertexAttrib1f vertexAttrib2f vertexAttrib3f vertexAttrib4f vertexAttrib1fv vertexAttrib2fv', 'render_gl', 'Managed resources and typed arrays with selected overloads.')
partial('WebGLRenderingContextBase', 'vertexAttrib3fv vertexAttrib4fv', 'render_gl', 'Managed resources and typed arrays with selected overloads.')
bound('WebGLRenderingContextBase', 'blendColor blendEquation blendEquationSeparate blendFuncSeparate clearDepth clearStencil', 'render_gl', 'Typed command using WebGL numeric constants.')
bound('WebGLRenderingContextBase', 'colorMask cullFace depthFunc depthMask depthRange disableVertexAttribArray', 'render_gl', 'Typed command using WebGL numeric constants.')
bound('WebGLRenderingContextBase', 'finish flush frontFace generateMipmap hint lineWidth', 'render_gl', 'Typed command using WebGL numeric constants.')
bound('WebGLRenderingContextBase', 'pixelStorei polygonOffset sampleCoverage stencilFunc stencilFuncSeparate stencilMask', 'render_gl', 'Typed command using WebGL numeric constants.')
bound('WebGLRenderingContextBase', 'stencilMaskSeparate stencilOp stencilOpSeparate', 'render_gl', 'Typed command using WebGL numeric constants.')
partial('WebGLRenderingContextBase', 'drawingBufferFormat drawingBufferColorSpace unpackColorSpace getContextAttributes getExtension checkFramebufferStatus', 'gl_query', 'Selected result forms for managed resources.')
partial('WebGLRenderingContextBase', 'getActiveAttrib getActiveUniform getAttachedShaders getAttribLocation getBufferParameter getParameter', 'gl_query', 'Selected result forms for managed resources.')
partial('WebGLRenderingContextBase', 'getFramebufferAttachmentParameter getProgramParameter getProgramInfoLog getRenderbufferParameter getShaderParameter getShaderPrecisionFormat', 'gl_query', 'Selected result forms for managed resources.')
partial('WebGLRenderingContextBase', 'getShaderInfoLog getShaderSource getTexParameter getUniform getUniformLocation getVertexAttrib', 'gl_query', 'Selected result forms for managed resources.')
partial('WebGLRenderingContextBase', 'getVertexAttribOffset isBuffer isEnabled isFramebuffer isProgram isRenderbuffer', 'gl_query', 'Selected result forms for managed resources.')
partial('WebGLRenderingContextBase', 'isShader isTexture', 'gl_query', 'Selected result forms for managed resources.')
bound('WebGLRenderingContextBase', 'drawingBufferWidth drawingBufferHeight isContextLost getSupportedExtensions getError', 'gl_query', 'State readback.')
partial('WebGLRenderingContextOverloads', 'bufferSubData compressedTexImage2D compressedTexSubImage2D texSubImage2D uniform1fv uniform2fv', 'render_gl', 'Managed resources and typed arrays with selected overloads.')
partial('WebGLRenderingContextOverloads', 'uniform3fv uniform4fv uniform1iv uniform2iv uniform3iv uniform4iv', 'render_gl', 'Managed resources and typed arrays with selected overloads.')
partial('WebGL2RenderingContextBase', 'copyBufferSubData blitFramebuffer framebufferTextureLayer invalidateFramebuffer invalidateSubFramebuffer renderbufferStorageMultisample', 'render_gl', 'Managed resources and typed arrays with selected overloads.')
partial('WebGL2RenderingContextBase', 'texStorage2D texStorage3D texImage3D texSubImage3D copyTexSubImage3D compressedTexImage3D', 'render_gl', 'Managed resources and typed arrays with selected overloads.')
partial('WebGL2RenderingContextBase', 'compressedTexSubImage3D uniform1ui uniform2ui uniform3ui uniform4ui uniform1uiv', 'render_gl', 'Managed resources and typed arrays with selected overloads.')
partial('WebGL2RenderingContextBase', 'uniform2uiv uniform3uiv uniform4uiv uniformMatrix3x2fv uniformMatrix4x2fv uniformMatrix2x3fv', 'render_gl', 'Managed resources and typed arrays with selected overloads.')
partial('WebGL2RenderingContextBase', 'uniformMatrix4x3fv uniformMatrix2x4fv uniformMatrix3x4fv vertexAttribI4i vertexAttribI4iv vertexAttribI4ui', 'render_gl', 'Managed resources and typed arrays with selected overloads.')
partial('WebGL2RenderingContextBase', 'vertexAttribI4uiv vertexAttribIPointer drawElementsInstanced drawRangeElements clearBufferfv clearBufferiv', 'render_gl', 'Managed resources and typed arrays with selected overloads.')
partial('WebGL2RenderingContextBase', 'clearBufferuiv clearBufferfi createQuery deleteQuery beginQuery createSampler', 'render_gl', 'Managed resources and typed arrays with selected overloads.')
partial('WebGL2RenderingContextBase', 'deleteSampler bindSampler samplerParameteri samplerParameterf fenceSync deleteSync', 'render_gl', 'Managed resources and typed arrays with selected overloads.')
partial('WebGL2RenderingContextBase', 'waitSync createTransformFeedback deleteTransformFeedback bindTransformFeedback beginTransformFeedback transformFeedbackVaryings', 'render_gl', 'Managed resources and typed arrays with selected overloads.')
partial('WebGL2RenderingContextBase', 'bindBufferBase bindBufferRange uniformBlockBinding', 'render_gl', 'Managed resources and typed arrays with selected overloads.')
bound('WebGL2RenderingContextBase', 'readBuffer drawBuffers endQuery endTransformFeedback pauseTransformFeedback resumeTransformFeedback', 'render_gl', 'Typed command using WebGL numeric constants.')
partial('WebGL2RenderingContextBase', 'getBufferSubData getInternalformatParameter getFragDataLocation isQuery getQuery getQueryParameter', 'gl_query', 'Selected result forms for managed resources.')
partial('WebGL2RenderingContextBase', 'isSampler getSamplerParameter isSync clientWaitSync getSyncParameter isTransformFeedback', 'gl_query', 'Selected result forms for managed resources.')
partial('WebGL2RenderingContextBase', 'getTransformFeedbackVarying getIndexedParameter getUniformIndices getActiveUniforms getUniformBlockIndex getActiveUniformBlockParameter', 'gl_query', 'Selected result forms for managed resources.')
partial('WebGL2RenderingContextBase', 'getActiveUniformBlockName isVertexArray', 'gl_query', 'Selected result forms for managed resources.')
partial('WebGL2RenderingContextOverloads', 'bufferSubData texSubImage2D compressedTexImage2D compressedTexSubImage2D uniform1fv uniform2fv', 'render_gl', 'Managed resources and typed arrays with selected overloads.')
partial('WebGL2RenderingContextOverloads', 'uniform3fv uniform4fv uniform1iv uniform2iv uniform3iv uniform4iv', 'render_gl', 'Managed resources and typed arrays with selected overloads.')
partial('WebGLRenderingContextBase', 'compileShader shaderSource linkProgram createProgram useProgram deleteProgram', 'render_gl', 'Managed program and shader IDs, including independent compilation and linking.')
bound('WebGLRenderingContextBase', 'clear clearColor enable disable blendFunc viewport scissor', 'render_gl', 'Use the corresponding raw Action for independent state changes and signed coordinates.')
partial('WebGLRenderingContextBase', 'canvas', 'gl_query', 'Returns the mounted canvas ID.')
bound('WebGLRenderingContextBase', 'makeXRCompatible', 'make_xr_compatible', 'Waits for compatibility where available.')
