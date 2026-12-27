  function setupPacket(reader) {
    const requestType = ['standard', 'class', 'vendor'][reader.number()]
    const recipient = ['device', 'interface', 'endpoint', 'other'][reader.number()]
    const request = reader.number(), value = reader.number(), index = reader.number()
    if (request > 255 || value > 65535 || index > 65535) throw invalid
    return { requestType, recipient, request, value, index }
  }
  function usbStatus(result) {
    const status = ['ok', 'stall', 'babble'].indexOf(result.status)
    if (status < 0) throw invalid
    return unsigned(status)
  }
  function usbData(data) {
    return data ? [unsigned(1), ...deviceBytes(data)] : [unsigned(0)]
  }
  function inputPacket(packet) { return [usbStatus(packet), ...usbData(packet.data)] }
  function outputPacket(packet) { return [usbStatus(packet), unsigned(packet.bytesWritten)] }
  function usbTransfer(method, incoming, control, timed) {
    return deviceOperation('usb', async (device, reader) => {
      if (!device[method]) return unsupported
      const endpoint = control ? setupPacket(reader) : reader.number()
      if (!control && (!endpoint || endpoint > 15)) return invalid
      const args = [endpoint]
      const payload = incoming ? undefined : reader.payload
      const limit = control ? 65535 : 1048576
      if (payload) {
        if (payload.length > limit) return tooLarge
        args.push(payload.slice())
      }
      if (timed) {
        const count = reader.number()
        if (!count || count > 1024) return invalid
        const lengths = Array.from({ length: count }, reader.number)
        const total = lengths.reduce((sum, length) => sum + length, 0)
        if (total > limit) return tooLarge
        if (payload && total !== payload.length) return invalid
        args.push(lengths)
      } else if (incoming) {
        const length = reader.number()
        if (length > limit) return tooLarge
        args.push(length)
      }
      const result = await device[method](...args)
      const packet = incoming ? inputPacket : outputPacket
      if (!timed) return packet(result)
      const parts = incoming ? usbData(result.data) : []
      parts.push(unsigned(result.packets.length), ...result.packets.flatMap(packet))
      return parts
    })
  }
  host.web_async_peripheral_control_in = usbTransfer('controlTransferIn', true, true, false)
  host.web_async_peripheral_control_out = usbTransfer('controlTransferOut', false, true, false)
  host.web_async_peripheral_transfer_in = usbTransfer('transferIn', true, false, false)
  host.web_async_peripheral_transfer_out = usbTransfer('transferOut', false, false, false)
  host.web_async_peripheral_isochronous_in = usbTransfer('isochronousTransferIn', true, false, true)
  host.web_async_peripheral_isochronous_out = usbTransfer('isochronousTransferOut', false, false, true)
