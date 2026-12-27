  host.web_forms_form_data = operation(reader => {
    const form = formNode(reader)
    const entries = new FormData(form, submitter(reader, form))
    const created = [], parts = []
    let count = 0, size = 0
    try {
      for (const [name, value] of entries) {
        if (++count > 1024) throw tooLarge
        const file = typeof value !== 'string'
        const fields = file ? [name, value.name, value.type] : [name, value]
        parts.push(unsigned(+file))
        for (const text of fields) {
          if (text.length > 1048576) throw tooLarge
          const bytes = utf8.encode(text)
          size += bytes.length
          if (size > 1048576) throw tooLarge
          parts.push(...field(bytes))
        }
        if (file) {
          const blob = registerBlob(value, form, created)
          if (typeof blob === 'number') throw blob
          parts.push(...blob)
        }
      }
      return [unsigned(count), ...parts]
    } catch (error) {
      for (const id of created) blobs.close(id)
      throw error
    }
  })
