  const svg = 'http://www.w3.org/2000/svg'
  const math = 'http://www.w3.org/1998/Math/MathML'
  const activeTags = new Set(['base', 'embed', 'frame', 'frameset', 'iframe', 'meta', 'object', 'script', 'style',
    'animate', 'animatemotion', 'animatetransform', 'set', 'discard', 'handler'])
  const resourceAttributes = new Set(['src', 'srcset', 'imagesrcset', 'poster', 'background', 'ping', 'attributionsrc',
    'manifest', 'lowsrc', 'dynsrc', 'style', 'action', 'formaction'])
  const presentation = new Set(['fill', 'stroke', 'marker', 'marker-start', 'marker-mid', 'marker-end', 'clip-path',
    'mask', 'filter', 'cursor', 'color-profile'])
  class DomValidationError extends RangeError {}
  function requireDom(condition, reason = 'invalid-command') {
    if (!condition) throw new DomValidationError(reason)
  }
  function checkElement(tag, namespace, resources, unsafe) {
    if (unsafe) return
    const name = tag.toLowerCase()
    requireDom(!name.includes(':') && !activeTags.has(name), 'forbidden-element')
    if (!namespace) {
      requireDom(!name.includes('-') || (platform.elements?.includes(name) && customElements.get(name)))
      requireDom(resources || name !== 'link', 'resource-grant-required')
    }
  }
  function localStyle(value) {
    return !/[\\]|(?:url|image|image-set|src|paint|element|attr)\s*\(/i.test(value)
  }
  function attribute(node, name, value, resources, unsafe) {
    if (unsafe) return value
    const key = name.toLowerCase().split(':').pop()
    requireDom(!key.startsWith('on') && !['srcdoc', 'is', 'nonce'].includes(key), 'forbidden-attribute')
    if (value === undefined) return
    if (resourceAttributes.has(key)) requireDom(resources, 'resource-grant-required')
    if (!resources && presentation.has(key)) requireDom(localStyle(value), 'resource-grant-required')
    if (key === 'href' || key === 'action' || key === 'formaction' || key === 'src') {
      const link = key === 'href' && ['a', 'area'].includes(node.localName)
      if (!link && !resources) {
        requireDom(value.startsWith('#') && node.namespaceURI === svg && node.localName !== 'use')
      }
      const url = new URL(value, document.baseURI)
      const protocol = url.protocol
      if (link && (protocol === 'mailto:' || protocol === 'tel:')) return url.href
      if (resources && (key === 'src' || (key === 'href' && !link))) {
        if (protocol === 'blob:' || protocol === 'data:') return value
      }
      requireDom(protocol === 'http:' || protocol === 'https:')
      return value.startsWith('#') ? value : url.href
    }
    return value
  }
  function protectLink(node) {
    if (node.localName !== 'a' && node.localName !== 'area') return
    const rel = (node.getAttribute('rel') ?? '').split(/\s+/).filter(token => token && token.toLowerCase() !== 'opener')
    node.setAttribute('rel', [...new Set([...rel, 'noopener', 'noreferrer'])].join(' '))
  }
