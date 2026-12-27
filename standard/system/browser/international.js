  const formatters = new Map()
  function formatter(type, locale, options) {
    const constructor = globalThis.Intl?.[type]
    if (!constructor) throw unsupported
    if (locale.length > 256) throw invalid
    const key = JSON.stringify([type, locale, options])
    let instance = formatters.get(key)
    if (!instance) {
      instance = new constructor(locale || undefined, options)
      if (formatters.size === 32) formatters.delete(formatters.keys().next().value)
      formatters.set(key, instance)
    }
    return instance
  }
  host.web_intl_languages = () => {
    const languages = globalThis.navigator?.languages
    if (!languages) return unsupported
    return supply(active, [unsigned(languages.length), ...languages.flatMap(field)])
  }
  host.web_intl_format_number = operation(reader => {
    const locale = reader.text(), value = reader.double()
    const style = ['decimal', 'percent', 'currency', 'unit'][reader.number()]
    const options = { style }
    if (style === 'currency' || style === 'unit') {
      const unit = reader.text()
      if (unit.length > 128) return invalid
      options[style] = unit
    }
    return field(formatter('NumberFormat', locale, options).format(value))
  })
  host.web_intl_format_datetime = operation(reader => {
    const locale = reader.text(), instant = reader.double(), timeZone = reader.text()
    const styles = [undefined, 'short', 'medium', 'long', 'full']
    const dateStyle = styles[reader.number()], timeStyle = styles[reader.number()]
    if (timeZone.length > 256 || (!dateStyle && !timeStyle)) return invalid
    return field(formatter('DateTimeFormat', locale, { timeZone: timeZone || undefined, dateStyle, timeStyle }).format(instant))
  })
  host.web_intl_format_relative = operation(reader => {
    const locale = reader.text(), value = reader.double()
    const unit = ['second', 'minute', 'hour', 'day', 'week', 'month', 'quarter', 'year'][reader.number()]
    return field(formatter('RelativeTimeFormat', locale, {}).format(value, unit))
  })
  host.web_intl_collate = operation(reader => {
    const locale = reader.text(), left = reader.text(), right = reader.text()
    const sensitivity = ['base', 'accent', 'case', 'variant'][reader.number()]
    const comparison = formatter('Collator', locale, { sensitivity, numeric: reader.flag() }).compare(left, right)
    return [unsigned(1 + Math.sign(comparison))]
  })
  host.web_intl_plural = operation(reader => {
    const locale = reader.text(), value = reader.double(), type = reader.flag() ? 'ordinal' : 'cardinal'
    const category = formatter('PluralRules', locale, { type }).select(value)
    return [unsigned(['zero', 'one', 'two', 'few', 'many', 'other'].indexOf(category))]
  })
  host.web_intl_segment = operation(reader => {
    const locale = reader.text(), text = reader.text()
    const granularity = ['grapheme', 'word', 'sentence'][reader.number()], limit = reader.number()
    if (text.length > 1048576) return tooLarge
    const parts = []
    let start = 0, count = 0
    for (const segment of formatter('Segmenter', locale, { granularity }).segment(text)) {
      if (++count > Math.min(limit, 16384)) return tooLarge
      const end = start + utf8.encode(segment.segment).length
      parts.push(unsigned(start), unsigned(end), unsigned(+!!segment.isWordLike))
      start = end
    }
    return [unsigned(count), ...parts]
  })
