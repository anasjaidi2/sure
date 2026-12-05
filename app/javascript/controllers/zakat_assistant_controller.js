import { Controller } from "@hotwired/stimulus";

// Fills the zakat assistant's question field when a suggestion chip is
// clicked, so a beginner can start with one tap.
export default class extends Controller {
  static targets = ["input"];

  fill(event) {
    const chip = event.currentTarget;
    const input = this.inputTarget;
    if (!input) return;

    input.value = chip.dataset.suggestion;
    input.focus();
  }
}
