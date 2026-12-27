  function usbCommand(method, parameters = () => []) {
    return deviceOperation('usb', async (device, reader) => {
      if (!device[method]) return unsupported
      const args = parameters(reader)
      if (args.some(value => typeof value === 'number' && value > 255)) return invalid
      await device[method](...args)
      return 0
    })
  }
  host.web_async_peripheral_open_usb = usbCommand('open')
  host.web_async_peripheral_close_usb = usbCommand('close')
  host.web_async_peripheral_forget_usb = usbCommand('forget')
  host.web_async_peripheral_reset_usb = usbCommand('reset')
  host.web_async_peripheral_configure_usb = usbCommand('selectConfiguration', reader => [reader.number()])
  host.web_async_peripheral_claim_usb = usbCommand('claimInterface', reader => [reader.number()])
  host.web_async_peripheral_release_usb = usbCommand('releaseInterface', reader => [reader.number()])
  host.web_async_peripheral_alternate_usb = usbCommand('selectAlternateInterface', reader => [reader.number(), reader.number()])
  host.web_async_peripheral_clear_usb_halt = usbCommand('clearHalt', reader => [reader.flag() ? 'out' : 'in', reader.number()])
