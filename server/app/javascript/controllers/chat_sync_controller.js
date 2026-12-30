import { Controller } from "@hotwired/stimulus"
import { Turbo } from "@hotwired/turbo-rails"

// A job can finish between rendering the page and subscribing to Action Cable.
// Catch up once the subscription is live, leaving the draft input untouched.
export default class extends Controller {
  static values = { url: String, pending: Boolean }

  connect() {
    this.revision = 0
    this.observer = new MutationObserver(() => this.sync())
    this.observer.observe(this.element, { attributeFilter: ["connected"] })
    this.sync()
  }

  disconnect() {
    this.observer.disconnect()
    this.request?.abort()
  }

  received() {
    this.revision++
  }

  async sync() {
    this.request?.abort()
    if (!this.element.hasAttribute("connected")) return
    if (!this.pendingValue && !document.getElementById("typing_placeholder")) return

    this.request = new AbortController()
    const { signal } = this.request
    try {
      // A broadcast during the fetch can make the returned transcript stale.
      let revision, html
      do {
        revision = this.revision
        const response = await fetch(this.urlValue, {
          headers: { Accept: "text/vnd.turbo-stream.html" },
          signal,
        })
        if (!response.ok || response.redirected) return
        html = await response.text()
      } while (revision !== this.revision)

      if (signal.aborted) return
      this.pendingValue = false
      Turbo.renderStreamMessage(html)
    } catch (error) {
      if (!signal.aborted) console.warn("Unable to refresh the chat after connecting", error)
    }
  }
}
