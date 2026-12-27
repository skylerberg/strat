  function drawing(reader) {
    const context = surface(reader).getContext('2d')
    if (!context) throw unsupported
    if (context.isContextLost?.()) throw contextLost
    return context
  }
  const composite = ['source-over', 'source-in', 'source-out', 'source-atop', 'destination-over',
    'destination-in', 'destination-out', 'destination-atop', 'lighter', 'copy', 'xor', 'multiply',
    'screen', 'overlay', 'darken', 'lighten', 'color-dodge', 'color-burn', 'hard-light', 'soft-light',
    'difference', 'exclusion', 'hue', 'saturation', 'color', 'luminosity']
  function drawCommands(context, reader) {
    const { number, double, text, flag } = reader
    const values = count => {
      if (count > 65536) throw tooLarge
      return Array.from({ length: count }, double)
    }
    const rule = () => flag() ? 'evenodd' : 'nonzero'
    function paint() {
      const kind = number()
      if (!kind) return text()
      const gradient = kind === 1 ? context.createLinearGradient(...values(4))
        : kind === 2 ? context.createRadialGradient(...values(6)) : context.createConicGradient(...values(3))
      for (let count = number(); count; count--) gradient.addColorStop(double(), text())
      return gradient
    }
    for (let count = number(); count; count--) {
      switch (number()) {
        case 0: context.save(); break
        case 1: context.restore(); break
        case 2: context.resetTransform(); break
        case 3: context.transform(...values(6)); break
        case 4: context.setTransform(...values(6)); break
        case 5: context.translate(double(), double()); break
        case 6: context.scale(double(), double()); break
        case 7: context.rotate(double()); break
        case 8: context.fillStyle = paint(); break
        case 9: context.strokeStyle = paint(); break
        case 10:
          context.lineWidth = double()
          context.lineCap = ['butt', 'round', 'square'][number()]
          context.lineJoin = ['miter', 'round', 'bevel'][number()]
          break
        case 11: context.setLineDash(values(number())); context.lineDashOffset = double(); break
        case 12: context.globalAlpha = double(); break
        case 13: context.globalCompositeOperation = composite[number()]; break
        case 14: context.clearRect(...values(4)); break
        case 15: context.fillRect(...values(4)); break
        case 16: context.strokeRect(...values(4)); break
        case 17: context.beginPath(); break
        case 18: context.closePath(); break
        case 19: context.moveTo(double(), double()); break
        case 20: context.lineTo(double(), double()); break
        case 21: context.quadraticCurveTo(...values(4)); break
        case 22: context.bezierCurveTo(...values(6)); break
        case 23: context.arc(...values(5), flag()); break
        case 24: context.arcTo(...values(5)); break
        case 25: context.ellipse(...values(7), flag()); break
        case 26: context.rect(...values(4)); break
        case 27: context.roundRect(...values(5)); break
        case 28: context.fill(rule()); break
        case 29: context.stroke(); break
        case 30: context.clip(rule()); break
        case 31:
          context.font = text()
          context.textAlign = ['start', 'end', 'left', 'right', 'center'][number()]
          context.textBaseline = ['top', 'hanging', 'middle', 'alphabetic', 'ideographic', 'bottom'][number()]
          break
        case 32: context.fillText(text(), double(), double()); break
        case 33: context.strokeText(text(), double(), double()); break
        case 34: context.drawImage(mountedElement(number()), ...values(4)); break
        case 35: context.drawImage(mountedElement(number()), ...values(8)); break
        case 36: {
          const [x, y, width, height] = region(reader)
          const bytes = reader.data()
          if (bytes.length !== width * height * 4) return invalid
          context.putImageData(new ImageData(new Uint8ClampedArray(bytes.buffer, bytes.byteOffset, bytes.length), width, height), x, y)
          break
        }
        case 37: context.imageSmoothingEnabled = flag(); break
        case 38:
          context.shadowColor = text()
          context.shadowBlur = double()
          context.shadowOffsetX = double()
          context.shadowOffsetY = double()
          break
        case 39: context.fill(new Path2D(text()), rule()); break
        case 40: context.stroke(new Path2D(text())); break
        case 41: context.clip(new Path2D(text()), rule()); break
        case 42: {
          const bitmap = bitmaps.get(number())
          if (!bitmap) return closed
          context.drawImage(bitmap, ...values(4))
          break
        }
        default: return invalid
      }
    }
    return 0
  }
  host.web_dom_canvas_draw = operation(reader => drawCommands(drawing(reader), reader))
  host.web_dom_canvas_measure = operation(reader => {
    const metrics = drawing(reader).measureText(reader.text())
    return [doubles(metrics.width, metrics.actualBoundingBoxLeft, metrics.actualBoundingBoxRight,
      metrics.actualBoundingBoxAscent, metrics.actualBoundingBoxDescent)]
  })
  host.web_dom_canvas_pixels = operation(reader => field(drawing(reader).getImageData(...region(reader)).data))
