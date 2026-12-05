import { Controller } from "@hotwired/stimulus";

export default class extends Controller {
  static targets = ["input", "thread", "turnTemplate", "errorTemplate"];

  disconnect() {
    this.request?.abort();
  }

  submitOnEnter(event) {
    if (event.shiftKey || event.isComposing) return;

    event.preventDefault();
    if (event.repeat || !this.inputTarget.value.trim()) return;

    this.inputTarget.form.requestSubmit();
  }

  async sendQuestion(event) {
    event.preventDefault();
    const input = this.inputTarget;
    const question = input.value.trim();
    if (!question || this.request) return;

    const form = event.currentTarget;
    const button = form.querySelector('button[type="submit"]');
    const body = new FormData(form);
    body.set("question", question);
    body.set("chat_fragment", "1");

    const turn = this.turnTemplateTarget.content.firstElementChild.cloneNode(true);
    turn.querySelector("bdi").textContent = question;
    const pending = turn.querySelector('[role="status"]');
    const thread = this.threadTarget;
    thread.hidden = false;
    thread.append(turn);
    thread.scrollTop = thread.scrollHeight;
    input.value = "";
    input.focus({ preventScroll: true });
    button.disabled = true;

    const request = new AbortController();
    this.request = request;
    try {
      const response = await fetch(form.action, {
        method: "POST",
        body,
        signal: request.signal,
        headers: { Accept: "text/html" },
      });
      if (!response.ok) throw new Error("Zakat assistant request failed");

      const document = new DOMParser().parseFromString(await response.text(), "text/html");
      const answer = document.querySelector("[data-zakat-assistant-answer]");
      if (!answer) throw new Error("Zakat assistant response is missing");

      const atBottom = thread.scrollHeight - thread.scrollTop - thread.clientHeight < 24;
      pending.replaceWith(answer);
      if (atBottom) thread.scrollTop = thread.scrollHeight;
    } catch (error) {
      if (error.name !== "AbortError") {
        pending.replaceWith(this.errorTemplateTarget.content.cloneNode(true));
        if (!input.value) input.value = question;
      }
    } finally {
      this.request = null;
      button.disabled = false;
    }
  }
}
