import { Component, html } from "../app/preact.mjs";
import { pollResult } from "../config/configview.mjs";

const CONTROL_HEADERS = { "Content-Type": "application/json", "X-Pithead-Control": "1" };

export function validatePasswordChange(current, next, confirm) {
  if (!next || next.length < 8) return "The new password must be at least 8 characters.";
  if (next.length > 128) return "The new password must be at most 128 characters.";
  if (new TextEncoder().encode(next).length > 72)
    return "The new password is too long: the login hash accepts at most 72 bytes.";
  if ([...next].some((c) => c === '"' || c < " " || c === "\u007f"))
    return "The new password must not contain double quotes or control characters.";
  if (next === current) return "The new password must be different from the current password.";
  if (next !== confirm) return "The two new passwords do not match.";
  return "";
}

export async function submitChangePassword(current, next, confirm) {
  const post = async () => {
    const res = await fetch("/api/auth/change-password", {
      method: "POST",
      headers: CONTROL_HEADERS,
      body: JSON.stringify({ current, new: next, confirm }),
    });
    return res.json().catch(() => null);
  };
  let out = await post();
  if (!out?.id || out.status !== "pending") return out;
  out = await pollResult(out.id, "pending");
  if (out.status !== "previewed") return out;
  out = await post();
  if (!out?.id || out.status !== "pending") return out;
  return pollResult(out.id, "previewed");
}

export async function signBackIn(username, password) {
  const res = await fetch("/api/auth/login", {
    method: "POST",
    headers: { "Content-Type": "application/json" },
    body: JSON.stringify({ username, password, remember: false }),
  });
  return res.ok;
}

export class ChangePassword extends Component {
  state = { phase: "form", error: "", current: "", next: "", confirm: "" };

  submit = async (event) => {
    event.preventDefault();
    const { current, next, confirm } = this.state;
    const err = validatePasswordChange(current, next, confirm);
    if (err) {
      this.setState({ error: err });
      return;
    }
    this.setState({ phase: "working", error: "" });
    try {
      const out = await submitChangePassword(current, next, confirm);
      if (out?.status === "applied") {
        if (this.props.username && (await signBackIn(this.props.username, next))) {
          this.setState({ phase: "done", current: "", next: "", confirm: "" });
          return;
        }
        this.setState({
          phase: "form",
          error:
            "The password changed, but signing back in failed. Sign in again with the new password.",
          current: "",
          next: "",
          confirm: "",
        });
        return;
      }
      this.setState({
        phase: "form",
        error: out?.error || "The password change was not applied.",
        current: "",
        next: "",
        confirm: "",
      });
    } catch (e) {
      this.setState({ phase: "form", error: String(e?.message || e), current: "" });
    }
  };

  render() {
    const { phase, error, current, next, confirm } = this.state;
    if (phase === "done")
      return html`<div role="status">
        <p>
          Password changed. Every other browser is signed out; this one is still signed in with
          the new password.
        </p>
        <button type="button" onClick=${() => this.setState({ phase: "form" })}>
          Change it again
        </button>
      </div>`;
    const working = phase === "working";
    return html`<form onSubmit=${this.submit}>
      ${error ? html`<p role="alert">${error}</p>` : null}
      <p class="muted">
        At least 8 characters. On the appliance this password is also the console root login, so
        it changes there too.
      </p>
      <label>
        Current password
        <input
          type="password"
          autocomplete="current-password"
          disabled=${working}
          value=${current}
          onInput=${(event) => this.setState({ current: event.target.value })}
        />
      </label>
      <label>
        New password
        <input
          type="password"
          autocomplete="new-password"
          disabled=${working}
          value=${next}
          onInput=${(event) => this.setState({ next: event.target.value })}
        />
      </label>
      <label>
        New password again
        <input
          type="password"
          autocomplete="new-password"
          disabled=${working}
          value=${confirm}
          onInput=${(event) => this.setState({ confirm: event.target.value })}
        />
      </label>
      <button type="submit" disabled=${working}>
        ${working ? "Changing…" : "Change password"}
      </button>
    </form>`;
  }
}
