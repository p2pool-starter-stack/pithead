import { html } from "../app/preact.mjs";
import { PreviewModal } from "../config/configpreview.mjs";
import { pathGet } from "../config/configsync.mjs";
import { ConfigView } from "../config/configview.mjs";

export const UI_KEY = "dashboard.ui";
export const UI_CHOICES = [
  { value: "sovereign", label: "Sovereign UI", href: "/ui/sovereign" },
  { value: "legacy", label: "Legacy UI", href: "/ui/legacy" },
];

export class UiSwitchPanel extends ConfigView {
  componentWillUnmount() {
    this.props.onDirtyChange?.(false);
  }
  editable() {
    return [
      ...this.state.editableKeys,
      ...this.state.confirmKeys,
      ...this.state.approvalKeys,
    ].includes(UI_KEY);
  }
  render() {
    const { phase, candidate, preview, error, result, confirmText, payoutSuffixes } = this.state;
    const busy = ["loading", "previewing", "committing"].includes(phase);
    const changed = this.state.editText !== this.state.pristine;
    if (["confirm", "committing"].includes(phase))
      return html`<${PreviewModal} modalRef=${this.modalRef} preview=${preview}
        confirmText=${confirmText} onConfirmText=${(value) => this.setState({ confirmText: value })}
        payoutSuffixes=${payoutSuffixes} onPayoutSuffix=${(chain, value) =>
          this.setState({ payoutSuffixes: { ...payoutSuffixes, [chain]: value } })}
        onConfirm=${() => this.commit()} onCancel=${() => this.modalRef.current?.close()}
        onClose=${() => this.setState({ phase: "form", preview: null })}
        busy=${phase === "committing"} />`;
    if (phase === "loading") return html`<p role="status">Reading the host's current setting…</p>`;
    if (phase === "disabled")
      return html`<p>The host control channel is off, so this setting is read-only here. Enable
        <code>dashboard.control</code>, or set <code>dashboard.ui</code> and run
        <code>./pithead apply</code>.</p>`;
    if (phase === "error") return html`<p role="alert">${error}</p>`;
    const current = pathGet(candidate, UI_KEY) || "sovereign";
    const applied = phase === "done" && result?.status === "applied";
    return html`<div class="ui-switch">
      <label>
        Interface served at this address
        <select
          value=${current}
          disabled=${busy || !this.editable() || phase === "done"}
          onChange=${(event) =>
            this.onFieldEdit({ key: UI_KEY, type: "select" }, event.target.value)}
        >
          ${UI_CHOICES.map(
            ({ value, label }) =>
              html`<option value=${value} selected=${value === current}>${label}</option>`,
          )}
        </select>
      </label>
      <p class="muted">
        The other interface stays reachable at
        ${UI_CHOICES.map(
          ({ value, href }) =>
            html`${value === current ? null : html`<a href=${href}><code>${href}</code></a>`}`,
        )}
        either way, and its Settings switches back.
      </p>
      ${
        !this.editable()
          ? html`<p role="alert">The host does not permit this setting to be changed here.</p>`
          : null
      }
      ${
        error
          ? html`<p role="alert">
            ${typeof error === "string" ? error : "The host rejected this change."}
          </p>`
          : null
      }
      ${
        phase === "done"
          ? html`<div role="status">
            <p>
              ${
                applied
                  ? "Applied. The dashboard restarts to serve the new interface: reload this page once it is back."
                  : "The change was not applied. Its host result remains available in the configuration editor."
              }
            </p>
            <button type="button" onClick=${() => this.load()}>Back to the setting</button>
          </div>`
          : null
      }
      ${
        changed && phase !== "done"
          ? html`<button type="button" disabled=${busy} onClick=${() => this.save()}>
            ${phase === "previewing" ? "Preparing review…" : "Review and apply change"}
          </button>`
          : null
      }
    </div>`;
  }
}
