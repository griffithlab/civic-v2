import { Controller } from "@hotwired/stimulus"

// Minimal controller for copying text to the clipboard.
// Usage: <button data-controller="clipboard" data-clipboard-text-value="..." data-action="click->clipboard#copy">Copy</button>
export default class extends Controller {
  static values = { text: String }
  static targets = ["answer", "label"]

  disconnect() {
    clearTimeout(this.resetLabel)
  }

  async copyAnswer() {
    const answer = this.answerTarget
    const text = answer.innerText.trim()
    // Keep the text node in place so copy feedback doesn't scroll the transcript.
    const label = this.labelTarget.firstChild
    try {
      // Preserve record links and tables when pasting into a rich text editor.
      if (window.ClipboardItem && navigator.clipboard?.write) {
        await navigator.clipboard.write([new ClipboardItem({
          "text/plain": new Blob([text], { type: "text/plain" }),
          "text/html": new Blob([answer.innerHTML], { type: "text/html" }),
        })])
      } else {
        await navigator.clipboard.writeText(text)
      }
      label.data = "Copied!"
    } catch {
      window.getSelection()?.selectAllChildren(answer)
      label.data = "Copy manually"
    }
    clearTimeout(this.resetLabel)
    this.resetLabel = setTimeout(() => label.data = "Copy answer", 2000)
  }

  copy() {
    navigator.clipboard.writeText(this.textValue).then(() => {
      const original = this.element.textContent
      this.element.textContent = "Copied!"
      setTimeout(() => this.element.textContent = original, 2000)
    }).catch(() => {
      // Fallback: select the text in the nearest input for manual copy
      const input = this.element.closest("[data-share-notification]")?.querySelector("input")
      if (input) input.select()
    })
  }
}
