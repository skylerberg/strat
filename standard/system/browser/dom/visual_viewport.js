  function visualViewportFields(viewport) {
    return doubles(viewport.offsetLeft, viewport.offsetTop, viewport.pageLeft, viewport.pageTop,
      viewport.width, viewport.height, viewport.scale)
  }
  host.web_dom_visual_viewport = () => globalThis.visualViewport
    ? supply(active, [visualViewportFields(globalThis.visualViewport)]) : unsupported
