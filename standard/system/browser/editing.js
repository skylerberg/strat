  function readPoint(reader) {
    const node = mountedNode(reader.number()), offset = reader.number()
    if (offset > (node.nodeType === 3 ? node.length : node.childNodes.length)) throw invalid
    return [node, offset]
  }
  function readRange(reader) {
    const start = readPoint(reader), end = readPoint(reader)
    if (start[0].getRootNode() !== end[0].getRootNode()) throw invalid
    const range = document.createRange()
    range.setStart(...start)
    range.setEnd(...end)
    if (range.collapsed) range.setEnd(...start)
    return range
  }
  host.web_edit_editable = operation(reader => {
    const element = mountedElement(reader.number())
    if (!(element instanceof HTMLElement) || element === mount.root) return invalid
    element.contentEditable = ['inherit', 'false', 'plaintext-only', 'true'][reader.number()]
    return 0
  })
  host.web_edit_selection = () => {
    if (!mount) return closed
    const selection = document.getSelection()
    const anchor = mount.identities.get(selection?.anchorNode), focus = mount.identities.get(selection?.focusNode)
    if (anchor === undefined || focus === undefined) return supply(active, [unsigned(0)])
    try {
      mountedNode(anchor)
      mountedNode(focus)
      return supply(active, [unsigned(1), unsigned(anchor), unsigned(selection.anchorOffset), unsigned(focus), unsigned(selection.focusOffset)])
    } catch (error) { return webError(error) }
  }
  host.web_edit_select_range = operation(reader => {
    const anchor = readPoint(reader), focus = readPoint(reader)
    if (anchor[0].getRootNode() !== focus[0].getRootNode()) return invalid
    document.getSelection().setBaseAndExtent(...anchor, ...focus)
    return 0
  })
  host.web_edit_range_text = operation(reader => field(readRange(reader).toString()))
  host.web_edit_range_rects = operation(reader => {
    const rects = readRange(reader).getClientRects()
    if (rects.length > 4096) return tooLarge
    return [unsigned(rects.length), ...Array.from(rects, rect => doubles(rect.x, rect.y, rect.width, rect.height))]
  })
  host.web_edit_replace_text = operation(reader => {
    const node = mountedNode(reader.number()), start = reader.number(), end = reader.number()
    if (node.nodeType !== 3 || start > end || end > node.length) return invalid
    node.replaceData(start, end - start, reader.text())
    return 0
  })
