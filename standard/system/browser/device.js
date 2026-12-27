  const devices = resources(4, device => device.destroy())
  host.web_gpu_close_gpu = operation(reader => { devices.close(reader.number()); return 0 })
