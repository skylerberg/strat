  host.web_gpu_path_contains = operation(reader => {
    const context = drawing(reader)
    return [unsigned(+context.isPointInPath(new Path2D(reader.text()), reader.double(), reader.double()))]
  })
