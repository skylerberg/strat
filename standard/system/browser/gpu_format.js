  host.web_graphics_gpu_format = () => globalThis.navigator?.gpu ? supply(active, field(navigator.gpu.getPreferredCanvasFormat())) : unsupported
