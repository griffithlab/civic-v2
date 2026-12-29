import { Controller } from "@hotwired/stimulus"

export default class extends Controller {
  static targets = ["input", "send"]

  // Turbo replaces only Send when a response finishes. Recheck the draft
  // already in the textarea as well as the server's pending state.
  sendTargetConnected() {
    this.update()
  }

  update() {
    this.sendTarget.disabled = this.sendTarget.dataset.pending === "true" || !this.inputTarget.value.trim()
  }
}
