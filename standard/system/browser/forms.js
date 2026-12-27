  function formNode(reader) {
    const form = mountedElement(reader.number())
    if (!(form instanceof HTMLFormElement)) throw invalid
    const controls = Object.getOwnPropertyDescriptor(HTMLFormElement.prototype, 'elements').get.call(form)
    for (const control of controls) {
      const id = mount.identities.get(control)
      if (id === undefined || mountedElement(id) !== control) throw denied
    }
    return form
  }
  function submitter(reader, form) {
    if (!reader.flag()) return undefined
    const node = mountedElement(reader.number())
    if (node.form !== form) throw invalid
    return node
  }
  host.web_forms_validate = operation(reader => {
    const node = mountedElement(reader.number())
    const method = reader.flag() ? 'reportValidity' : 'checkValidity'
    if (typeof node[method] !== 'function') return invalid
    return [unsigned(+node[method]())]
  })
  host.web_forms_validity = operation(reader => {
    const node = mountedElement(reader.number())
    const state = node.validity
    if (!state) return invalid
    const flags = [state.valid, state.valueMissing, state.typeMismatch, state.patternMismatch, state.tooLong,
      state.tooShort, state.rangeUnderflow, state.rangeOverflow, state.stepMismatch, state.badInput, state.customError]
    return [Uint8Array.from(flags), ...field(node.validationMessage)]
  })
  host.web_forms_set_validity = operation(reader => {
    mountedElement(reader.number()).setCustomValidity(reader.text())
    return 0
  })
  host.web_forms_reset_form = operation(reader => {
    HTMLFormElement.prototype.reset.call(formNode(reader))
    return 0
  })
  host.web_forms_request_submit = operation(reader => {
    const form = formNode(reader), button = submitter(reader, form)
    const attr = (element, name) => Element.prototype.getAttribute.call(element, name)
    const action = (button && attr(button, 'formaction')) ?? attr(form, 'action')
    const url = new URL(action || location.href, document.baseURI)
    if (url.origin !== location.origin || !['http:', 'https:'].includes(url.protocol)) return denied
    submitting = form
    try { HTMLFormElement.prototype.requestSubmit.call(form, button) }
    finally { submitting = undefined }
    return 0
  })
