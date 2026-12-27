  const bitmaps = resources(128, image => image.close())
  function storeBitmap(image) {
    const id = bitmaps.add(image)
    if (id < 0) { image.close(); return id }
    return [unsigned(id)]
  }
  host.web_gpu_close_bitmap = operation(reader => { bitmaps.close(reader.number()); return 0 })
