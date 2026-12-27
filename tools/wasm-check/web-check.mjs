export async function checkWeb(api, root, check) {
  check(await api.stage(), 'mount web features')
  const section = root.querySelector('section')
  check(section.role === 'status' && section.ariaLive === 'polite', 'ARIA live role')
  const color = api.triangle()
  check(color === 'green', 'WebGL triangle returned ' + color)
  const png = await api.png(65536)
  check(String(png.slice(0, 8)) === '137,80,78,71,13,10,26,10', 'PNG signature')
  check(!(await api.png(4)).length, 'canvas byte limit')
  check(await api.playback(), 'media properties')
  const video = root.querySelector('video')
  video.play = () => Promise.reject(new DOMException('gesture required', 'NotAllowedError'))
  check(await api.play_denied(), 'playback denial')
  const drag = new DataTransfer()
  section.dispatchEvent(new DragEvent('dragstart', { dataTransfer: drag }))
  check(drag.getData('text/plain') === 'source', 'synchronous drag payload')
  check(!section.dispatchEvent(new DragEvent('dragover', { cancelable: true, dataTransfer: drag })) && await api.dragged(), 'drag over')
  const data = new DataTransfer()
  data.setData('text/plain', 'example')
  data.items.add(new File([new Uint8Array([1, 2, 255])], 'data.bin'))
  const drop = () => {
    check(!section.dispatchEvent(new DragEvent('drop', { cancelable: true, dataTransfer: data })), 'drop action')
    return api.dropped()
  }
  const first = await drop()
  check(String(await api.file_bytes(first)) === '1,2,255', 'bounded file bytes')
  check(String(await api.file_slice(first)) === '0,2,255', 'append a file slice to a prefix')
  const preview = await api.preview(first)
  check(await drop() !== first && !(await api.file_bytes(first)).length, 'expired file reference')
  let clipboard = ''
  let stops = 0
  const stream = new MediaStream()
  stream.getTracks = () => [{ stop() { stops++ } }]
  Object.defineProperty(navigator, 'clipboard', { configurable: true, value: {
    async readText() { return clipboard },
    async writeText(text) { clipboard = text },
  } })
  const devices = {
    async getUserMedia(options) {
      check(options.video && !options.audio, 'camera only')
      return stream
    },
  }
  Object.defineProperty(navigator, 'mediaDevices', { configurable: true, value: devices })
  try {
    check(await api.clipboard() && clipboard === 'hé', 'clipboard byte limit')
    check(await api.capture() && video.srcObject === stream, 'camera stream attachment')
    check(await api.release_camera() && stops === 1 && !video.srcObject, 'stop camera')
    let provide
    devices.getUserMedia = () => new Promise(resolve => { provide = resolve })
    const pending = api.capture()
    check(await api.release_camera() && !await pending, 'cancel pending camera')
    provide(stream)
    await Promise.resolve()
    check(stops === 2 && !video.srcObject, 'release late camera')
    devices.getUserMedia = async () => stream
    check(await api.capture(), 'restart capture')
    check((await fetch(preview)).ok, 'opened file survives a new drop')
    api.stop()
    check(await fetch(preview).then(() => false, () => true), 'unmount revokes file URL')
    check(stops === 3 && !video.srcObject, 'unmount stops camera')
  } finally {
    delete navigator.clipboard
    delete navigator.mediaDevices
  }
}
