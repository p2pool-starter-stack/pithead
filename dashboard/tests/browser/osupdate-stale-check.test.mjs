// #3430: after a terminal reboot verdict the control must drop its pre-reboot check, so
// reopening it in the same tab never offers the version just installed.
import { expect, test } from "./fixtures.mjs";

const terminalVerdicts = [
  {
    name: "updated",
    verdict: { outcome: "updated", from: "1.0.0", to: "2.0.0", ts: 1 },
    running: "v2.0.0",
  },
  {
    name: "rolled back",
    verdict: { outcome: "rolled_back", from: "1.0.0", to: "2.0.0", ts: 2 },
    running: "v1.0.0",
  },
];

async function mountHarness(ui) {
  await ui.mount(`
import { Component } from '/static/app/preact.mjs';
import { OsUpdateControl } from '/static/system/osupdate.mjs';

class Harness extends Component {
  constructor() {
    super();
    this.state = { os: { step: 'idle' }, running: 'v1.0.0' };
  }
  componentDidMount() {
    window.__setOsUpdateProps = (os, running) => this.setState({ os, running });
  }
  render() {
    return html\`<\${OsUpdateControl} os=\${this.state.os}
      version=\${{ text: this.state.running }} enabled=\${true} />\`;
  }
}

render(html\`<\${Harness} />\`, document.getElementById('fixture'));
`);
}

for (const terminal of terminalVerdicts) {
  test(`reopening after a ${terminal.name} verdict drops the pre-reboot check`, async ({
    page,
    ui,
  }) => {
    const actions = new Map();
    let n = 0;
    await page.route("**/api/control/os-update", (route) => {
      const { action } = route.request().postDataJSON();
      n += 1;
      const id = `fixture-${n}`;
      actions.set(id, action);
      return route.fulfill({ status: 202, json: { id } });
    });
    await page.route("**/api/control/result?**", (route) => {
      const id = new URL(route.request().url()).searchParams.get("id");
      const out =
        actions.get(id) === "check"
          ? { status: "checked", version: "v2.0.0", newer: true, size: 1048576 }
          : { status: "rebooting" };
      return route.fulfill({ json: out });
    });
    await page.route(/\/api\/state\?range=1h$/, (route) =>
      route.fulfill({ status: 503, json: {} }),
    );

    await mountHarness(ui);
    const dialog = page.getByRole("dialog", { name: "System update" });
    await page.getByRole("button", { name: "OS updates", exact: true }).click();
    await dialog.getByRole("button", { name: "Check now", exact: true }).click();
    await expect(dialog.getByText("Update v2.0.0 is available")).toBeVisible();
    await expect(dialog.getByRole("button", { name: "Download" })).toBeVisible();
    await dialog.getByRole("button", { name: "Close", exact: true }).click();
    await expect(dialog).toHaveCount(0);

    await page.evaluate(() =>
      window.__setOsUpdateProps({ step: "reboot-pending", version: "2.0.0" }, "v1.0.0"),
    );
    await page.getByRole("button", { name: "Reboot to finish the update to v2.0.0" }).click();
    await dialog.getByLabel(/Type REBOOT to confirm/).fill("REBOOT");
    await dialog.getByRole("button", { name: "Reboot now" }).click();
    await expect(dialog.getByText(/Rebooting/)).toBeVisible();

    await page.evaluate(
      ([verdict, running]) =>
        window.__setOsUpdateProps({ step: "idle", version: "2.0.0", verdict }, running),
      [terminal.verdict, terminal.running],
    );
    await expect(dialog).toHaveCount(0);

    await page.getByRole("button", { name: "OS updates", exact: true }).click();
    await expect(dialog.getByText(`Running ${terminal.running}.`)).toBeVisible();
    await expect(dialog.getByText(/is available/)).toHaveCount(0);
    await expect(dialog.getByRole("button", { name: /Download/ })).toHaveCount(0);
  });
}
