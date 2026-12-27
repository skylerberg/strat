  function recordStream(reader, stream, attach, release) {
    const mimeType = reader.text(), interval = reader.number()
    if (!globalThis.MediaRecorder || (mimeType && !MediaRecorder.isTypeSupported(mimeType))) throw unsupported
    if (!interval || interval > 0x7fffffff) throw invalid
    const recorder = new MediaRecorder(stream, { mimeType })
    const entry = { reading: false, ioError: unavailable, recorder }
    const id = bodies.add(entry)
    if (id < 0) throw id
    let output, detach, backlog = 0, count = 0, ended = false, writes = Promise.resolve()
    const budget = 4194304
    function stop() {
      if (ended) return
      ended = true
      recorder.ondataavailable = recorder.onstop = recorder.onerror = null
      if (recorder.state !== 'inactive') recorder.stop()
      detach?.()
      release?.()
    }
    function fail(code) {
      if (ended) return
      stop()
      output.error(code)
    }
    entry.body = readable(undefined, undefined, () => { clearTail(entry); stop() })
    try {
      entry.body.attach(new ReadableStream({ start(controller) { output = controller } },
        { highWaterMark: budget, size: chunk => chunk.length }))
      detach = attach(() => bodies.close(id, closed))
      recorder.ondataavailable = ({ data }) => {
        if (!data.size) return
        backlog += data.size
        if (++count > 64 || backlog > output.desiredSize) return fail(overflow)
        writes = writes.then(async () => {
          if (ended) return
          const bytes = new Uint8Array(await data.arrayBuffer())
          if (!ended) output.enqueue(bytes)
          count--
          backlog -= data.size
        }).catch(() => fail(unavailable))
      }
      recorder.onerror = () => fail(unavailable)
      recorder.onstop = () => writes.then(() => {
        if (ended) return
        stop()
        output.close()
      })
      recorder.start(interval)
      return [unsigned(id), ...field(recorder.mimeType)]
    } catch (error) {
      bodies.close(id, closed)
      throw error
    }
  }
  host.web_audio_stop_recording = operation(reader => {
    const recorder = bodies.get(reader.number())?.recorder
    if (!recorder) return closed
    if (recorder.state !== 'inactive') recorder.stop()
    return 0
  })
