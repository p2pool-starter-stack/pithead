import { Component, html } from "../app/preact.mjs";
import { pollResult } from "../config/configview.mjs";

const CONTROL_HEADERS = { "Content-Type": "application/json", "X-Pithead-Control": "1" };
const POLL_MS = 2000;
const COMMIT_POLL_MAX = 150;
const LOGIN_TRIES = 90;
const LOGIN_REFUSALS = 3;
const GATEWAY = [502, 503, 504];
const UNCONFIRMED =
  "The change could not be confirmed. Reload and sign in with the new password; if it is refused, use the current one.";

const pause = () => new Promise((resolve) => setTimeout(resolve, POLL_MS));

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

async function post(fields) {
  let res;
  let text;
  try {
    res = await fetch("/api/auth/change-password", {
      method: "POST",
      headers: CONTROL_HEADERS,
      body: JSON.stringify(fields),
    });
    text = await res.text();
  } catch {
    return { status: "dropped" };
  }
  try {
    return JSON.parse(text);
  } catch {
    return GATEWAY.includes(res.status) ? { status: "dropped" } : { error: text };
  }
}

async function watchCommit(id) {
  for (let i = 0; i < COMMIT_POLL_MAX; i++) {
    await pause();
    let out;
    try {
      const res = await fetch(`/api/control/result?id=${encodeURIComponent(id)}`);
      if (res.status === 401) return { status: "signed-out" };
      if (!res.ok || res.status === 202) continue;
      out = await res.json();
    } catch {
      continue;
    }
    if (out.status !== "previewed") return out;
  }
  return { status: "unknown" };
}

export async function submitChangePassword(current, next, confirm) {
  const fields = { current, new: next, confirm };
  let out = await post(fields);
  if (out.status === "pending") {
    const { id } = out;
    const preview = await pollResult(id, "pending");
    if (preview.status !== "previewed") return preview;
    out = await post({ ...fields, id });
  }
  return out.status === "committing" ? watchCommit(out.id) : out;
}

export async function signBackIn(username, password) {
  let refusals = 0;
  for (let i = 0; i < LOGIN_TRIES && refusals < LOGIN_REFUSALS; i++) {
    if (i) await pause();
    let res;
    try {
      res = await fetch("/api/auth/login", {
        method: "POST",
        headers: { "Content-Type": "application/json" },
        body: JSON.stringify({ username, password, remember: false }),
      });
    } catch {
      continue;
    }
    if (res.ok) return true;
    if (res.status === 401) refusals++;
    else if (!GATEWAY.includes(res.status)) return false;
  }
  return false;
}

export class ChangePassword extends Component {
  state = { phase: "form", error: "", current: "", next: "", confirm: "" };

  finish(phase, error = "") {
    this.setState({ phase, error, current: "", next: "", confirm: "" });
  }

  submit = async (event) => {
    event.preventDefault();
    const { current, next, confirm } = this.state;
    const { username } = this.props;
    const err = validatePasswordChange(current, next, confirm);
    if (err) {
      this.setState({ error: err });
      return;
    }
    this.setState({ phase: "working", error: "" });
    try {
      const out = await submitChangePassword(current, next, confirm);
      if (["applied", "signed-out", "dropped"].includes(out.status)) {
        if (username && (await signBackIn(username, next))) this.finish("done");
        else
          this.finish(
            "form",
            out.status === "applied"
              ? "The password changed, but signing back in failed. Sign in again with the new password."
              : UNCONFIRMED,
          );
        return;
      }
      this.finish(
        "form",
        out.status === "unknown"
          ? UNCONFIRMED
          : out.error || "The password change was not applied.",
      );
    } catch (e) {
      this.finish("form", String(e?.message || e));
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
    const alert = error ? html`<p role="alert">${error}</p>` : null;
    if (!working && this.props.writable === false)
      return html`<div>
        ${alert}
        <p class="muted">
          Changing the password needs an active session on a controllable host.
        </p>
      </div>`;
    return html`<form onSubmit=${this.submit}>
      ${alert}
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
