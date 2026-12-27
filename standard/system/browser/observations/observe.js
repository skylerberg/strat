  function rectangle(rect) {
    return doubles(rect.x, rect.y, rect.width, rect.height)
  }
  function observe(node, root, create, options) {
    return subscribeTo(queue => {
      const observer = create(queue)
      observer.observe(node, options)
      return () => observer.disconnect()
    }, root && root !== node ? [node, root] : [node])
  }
