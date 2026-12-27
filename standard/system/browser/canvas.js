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
      if (kind === $$canvasPaint.Solid$$) return text()
      if (kind === $$canvasPaint.Conic$$ && !context.createConicGradient) throw unsupported
      const gradient = kind === $$canvasPaint.Linear$$ ? context.createLinearGradient(...values(4))
        : kind === $$canvasPaint.Radial$$ ? context.createRadialGradient(...values(6)) : context.createConicGradient(...values(3))
      for (let count = number(); count; count--) gradient.addColorStop(double(), text())
      return gradient
    }
    for (let count = number(); count; count--) {
      switch (number()) {
        case $$canvasCommand.Save$$: context.save(); break
        case $$canvasCommand.Restore$$: context.restore(); break
        case $$canvasCommand.ResetTransform$$: context.resetTransform(); break
        case $$canvasCommand.Transform$$: context.transform(...values(6)); break
        case $$canvasCommand.SetTransform$$: context.setTransform(...values(6)); break
        case $$canvasCommand.Translate$$: context.translate(double(), double()); break
        case $$canvasCommand.Scale$$: context.scale(double(), double()); break
        case $$canvasCommand.Rotate$$: context.rotate(double()); break
        case $$canvasCommand.FillStyle$$: context.fillStyle = paint(); break
        case $$canvasCommand.StrokeStyle$$: context.strokeStyle = paint(); break
        case $$canvasCommand.Line$$:
          context.lineWidth = double()
          context.lineCap = ['butt', 'round', 'square'][number()]
          context.lineJoin = ['miter', 'round', 'bevel'][number()]
          break
        case $$canvasCommand.Dash$$: context.setLineDash(values(number())); context.lineDashOffset = double(); break
        case $$canvasCommand.Alpha$$: context.globalAlpha = double(); break
        case $$canvasCommand.Blend$$: context.globalCompositeOperation = composite[number()]; break
        case $$canvasCommand.ClearRect$$: context.clearRect(...values(4)); break
        case $$canvasCommand.FillRect$$: context.fillRect(...values(4)); break
        case $$canvasCommand.StrokeRect$$: context.strokeRect(...values(4)); break
        case $$canvasCommand.BeginPath$$: context.beginPath(); break
        case $$canvasCommand.ClosePath$$: context.closePath(); break
        case $$canvasCommand.MoveTo$$: context.moveTo(double(), double()); break
        case $$canvasCommand.LineTo$$: context.lineTo(double(), double()); break
        case $$canvasCommand.QuadraticTo$$: context.quadraticCurveTo(...values(4)); break
        case $$canvasCommand.BezierTo$$: context.bezierCurveTo(...values(6)); break
        case $$canvasCommand.Arc$$: context.arc(...values(5), flag()); break
        case $$canvasCommand.ArcTo$$: context.arcTo(...values(5)); break
        case $$canvasCommand.Ellipse$$: context.ellipse(...values(7), flag()); break
        case $$canvasCommand.Rect$$: context.rect(...values(4)); break
        case $$canvasCommand.RoundRect$$: context.roundRect(...values(5)); break
        case $$canvasCommand.Fill$$: context.fill(rule()); break
        case $$canvasCommand.Stroke$$: context.stroke(); break
        case $$canvasCommand.Clip$$: context.clip(rule()); break
        case $$canvasCommand.Font$$:
          context.font = text()
          context.textAlign = ['start', 'end', 'left', 'right', 'center'][number()]
          context.textBaseline = ['top', 'hanging', 'middle', 'alphabetic', 'ideographic', 'bottom'][number()]
          break
        case $$canvasCommand.FillText$$: context.fillText(text(), double(), double()); break
        case $$canvasCommand.StrokeText$$: context.strokeText(text(), double(), double()); break
        case $$canvasCommand.Image$$: context.drawImage(mountedElement(number()), ...values(4)); break
        case $$canvasCommand.Crop$$: context.drawImage(mountedElement(number()), ...values(8)); break
        case $$canvasCommand.Pixels$$: {
          const [x, y, width, height] = region(reader)
          const bytes = reader.data()
          if (bytes.length !== width * height * 4) return invalid
          context.putImageData(new ImageData(new Uint8ClampedArray(bytes.buffer, bytes.byteOffset, bytes.length), width, height), x, y)
          break
        }
        case $$canvasCommand.Smooth$$: context.imageSmoothingEnabled = flag(); break
        case $$canvasCommand.Shadow$$:
          context.shadowColor = text()
          context.shadowBlur = double()
          context.shadowOffsetX = double()
          context.shadowOffsetY = double()
          break
        case $$canvasCommand.FillPath$$: context.fill(new Path2D(text()), rule()); break
        case $$canvasCommand.StrokePath$$: context.stroke(new Path2D(text())); break
        case $$canvasCommand.ClipPath$$: context.clip(new Path2D(text()), rule()); break
        case $$canvasCommand.Bitmap$$: {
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
  host.web_dom_draw = operation(reader => drawCommands(drawing(reader), reader))
  host.web_dom_measure_text = operation(reader => {
    const metrics = drawing(reader).measureText(reader.text())
    return [doubles(metrics.width, metrics.actualBoundingBoxLeft, metrics.actualBoundingBoxRight,
      metrics.actualBoundingBoxAscent, metrics.actualBoundingBoxDescent)]
  })
  host.web_dom_canvas_pixels = operation(reader => field(drawing(reader).getImageData(...region(reader)).data))
