  host.web_async_rtc_media_devices = suspendOperation(async () => {
    if (!globalThis.navigator?.mediaDevices?.enumerateDevices) return unsupported
    const devices = await navigator.mediaDevices.enumerateDevices()
    if (devices.length > 256) return tooLarge
    return [unsigned(devices.length), ...devices.flatMap(device =>
      [device.kind, device.deviceId, device.groupId, device.label].flatMap(field))]
  })
  host.web_async_rtc_start_screen = pending((reader, request) => {
    if (!globalThis.navigator?.mediaDevices?.getDisplayMedia) return unsupported
    const node = pendingElement(request, reader.number()), audio = reader.flag()
    return attachCapture(node, request, () => navigator.mediaDevices.getDisplayMedia({ video: true, audio }))
  })
  host.web_async_rtc_constrain_video = pending(async (reader, request) => {
    const node = pendingElement(request, reader.number())
    if (!captures.has(node) || !node.srcObject) return unavailable
    const track = node.srcObject.getVideoTracks()[0]
    if (!track) return invalid
    await track.applyConstraints({ width: reader.number(), height: reader.number(), frameRate: reader.double() })
    return 0
  })
  host.web_async_rtc_picture_in_picture = pending(async (reader, request) => {
    const video = pendingElement(request, reader.number())
    if (!document.pictureInPictureEnabled) return unsupported
    if (!(video instanceof HTMLVideoElement)) return invalid
    if (reader.flag()) await video.requestPictureInPicture()
    else if (document.pictureInPictureElement === video) await document.exitPictureInPicture()
    else return invalid
    return 0
  })
