import { Controller } from "@hotwired/stimulus";

export default class extends Controller {
  static targets = ["select"];

  connect() {
    if (this.hasSelectTarget)
      this.options = Array.from(this.selectTarget.options);
  }

  filter(event) {
    const query = this.normalize(event.target.value.trim());
    const select = this.selectTarget;
    const selected = select.value;
    const matches = this.options.filter(
      (option) =>
        option.value === selected ||
        this.normalize(option.dataset.currencySearch).includes(query),
    );
    select.replaceChildren(...matches);
    select.value = selected;
  }

  focusSelect() {
    this.selectTarget.focus();
  }

  normalize(value) {
    return (value || "")
      .normalize("NFD")
      .replace(/\p{Diacritic}/gu, "")
      .toLocaleLowerCase();
  }
}
