import { Controller } from "@hotwired/stimulus"

const MAX_HEIGHT = 200

export default class extends Controller {
  connect() {
    this.resize()
  }

  resize() {
    this.element.style.height = "auto"
    // scrollHeight excludes borders, but the textarea uses border-box sizing.
    const height = this.element.scrollHeight + this.element.offsetHeight - this.element.clientHeight
    this.element.style.height = `${Math.min(height, MAX_HEIGHT)}px`
    this.element.style.overflowY = height > MAX_HEIGHT ? "auto" : "hidden"
  }

  submit(event) {
    if (event.key !== "Enter" || event.shiftKey || event.isComposing) return

    event.preventDefault()
    const form = this.element.form
    const submitter = form?.querySelector('[type="submit"]')
    if (!this.element.value.trim() || !submitter || submitter.disabled) return
    form.requestSubmit(submitter)
  }
}
