  function pageState() {
    return [Uint8Array.of(!document.hidden, document.hasFocus(), navigator.onLine), doubles(devicePixelRatio)]
  }
  host.web_forms_page_state = () => globalThis.document ? supply(active, pageState()) : unsupported
