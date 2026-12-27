  const usbHandles = new WeakMap()
  function usbHandle(device) {
    if (usbHandles.has(device)) return usbHandles.get(device)
    const id = peripherals.add({
      kind: 'usb', device, pending: new Set(),
      release() {
        usbHandles.delete(device)
        if (device.opened) return device.close()
      }
    })
    if (id < 0) throw id
    usbHandles.set(device, id)
    return id
  }
