import { expect, test } from "./fixtures.mjs";

const config = {
  monero: { rpc_lan_access: false, zmq_lan_access: false },
  tari: { grpc_lan_access: false },
  _core_keys: [],
  _editable_keys: [],
  _confirm_keys: ["monero.rpc_lan_access", "monero.zmq_lan_access", "tari.grpc_lan_access"],
  _approval_keys: [],
  _default_keys: [],
};

async function controlRoutes(page) {
  const posted = { preview: null, commit: null, doctor: false };
  await page.route("**/api/config", (route) => route.fulfill({ json: config }));
  await page.route("**/api/control/preview", async (route) => {
    posted.preview = route.request().postDataJSON();
    await route.fulfill({
      json: {
        id: "r1",
        status: "previewed",
        changes: [{ msg: "monero.rpc_lan_access false → true" }],
      },
    });
  });
  await page.route("**/api/control/commit", async (route) => {
    posted.commit = route.request().postDataJSON();
    await route.fulfill({ json: { id: "r1", status: "applied" } });
  });
  await page.route("**/api/control/diag-doctor", async (route) => {
    posted.doctor = true;
    await route.fulfill({ status: 202, json: { id: "d1" } });
  });
  await page.route("**/api/control/result**", (route) =>
    route.fulfill({
      json: {
        id: "d1",
        status: "applied",
        doctor: {
          checks: [{ id: "lan-guard", status: "ok", message: "The LAN-only source rule is live." }],
        },
      },
    }),
  );
  return posted;
}

test("LAN access switches: address with copy, apply review, and the LAN rule check", async ({
  page,
  ui,
}) => {
  ui.state.control_enabled = true;
  const posted = await controlRoutes(page);
  await ui.openPreview("?page=settings");

  const group = page.getByRole("region", { name: "LAN access" });
  await expect(group.getByRole("heading", { name: "LAN access" })).toBeVisible();
  await expect(group).toContainText("never exposes a port to the internet");
  const rpc = group.getByRole("checkbox", { name: "Monero wallet RPC" });
  const zmq = group.getByRole("checkbox", { name: "Monero ZMQ" });
  const grpc = group.getByRole("checkbox", { name: "Tari gRPC" });
  await expect(rpc).not.toBeChecked();
  await expect(group.getByText("100.68.38.126:18081")).toHaveCount(0);

  await rpc.check();
  await expect(group.getByText("100.68.38.126:18081")).toBeVisible();
  await expect(group.getByRole("button", { name: "Copy", exact: true })).toBeVisible();
  const apply = group.getByRole("button", { name: "Review and apply changes" });
  await expect(apply).toBeVisible();

  await rpc.uncheck();
  await expect(apply).toHaveCount(0);
  await rpc.check();

  await apply.click();
  const dialog = page.getByRole("dialog", { name: "Review changes" });
  await expect(dialog.getByText("monero.rpc_lan_access false → true")).toBeVisible();
  await dialog.getByRole("button", { name: "Confirm & apply" }).click();
  await expect(group.getByText("Applied.")).toBeVisible();
  expect(posted.preview.config).toMatchObject({ monero: { rpc_lan_access: true } });
  expect(posted.commit).toEqual({ id: "r1" });

  await expect(group.getByText("The LAN-only source rule is live.")).toBeVisible();
  expect(posted.doctor).toBe(true);

  await expect(rpc).toBeDisabled();
  await group.getByRole("button", { name: "Back to the switches" }).click();
  await expect(rpc).toBeEnabled();
  await zmq.check();
  await expect(group.getByText("100.68.38.126:18083")).toBeVisible();
  await grpc.check();
  await expect(group.getByText("100.68.38.126:18142")).toBeVisible();
});

test("LAN access switches explain the disconnected host", async ({ page, ui }) => {
  ui.state.control_enabled = false;
  await ui.openPreview("?page=settings");
  await expect(page.getByRole("heading", { name: "LAN access" })).toBeVisible();
  await expect(page.getByText("Sign in with an active session")).toBeVisible();
  await expect(page.getByText("Changing the password needs an active session")).toBeVisible();
  await expect(page.getByRole("heading", { name: "Tor diagnostics" })).toBeVisible();
  await expect(page.getByText("The Tor check needs an active session")).toBeVisible();
});

test("the payout, update and backup cards fit 375 px in light and dark", async ({ page, ui }) => {
  const monero = `48${"a".repeat(85)}ZZZZZZZZ`;
  ui.state.control_enabled = true;
  ui.state.update = { available: true, latest: "v9.9.9", url: "" };
  await page.route("**/api/config", (route) =>
    route.fulfill({
      json: {
        ...config,
        monero: { ...config.monero, wallet_address: monero },
        tari: { ...config.tari, wallet_address: "your_tari_wallet_address" },
      },
    }),
  );
  await page.route("**/api/control/backup", (route) =>
    route.fulfill({ status: 202, json: { id: "b1" } }),
  );
  await page.route("**/api/control/result**", (route) =>
    route.fulfill({
      json: {
        id: "b1",
        status: "applied",
        passphrase: "correct-horse-battery-staple-".repeat(3),
        archive: "pithead-backup.tar.gz.enc",
        contents: ["config.json"],
        ts: 1,
      },
    }),
  );
  await page.setViewportSize({ width: 375, height: 812 });
  await ui.openPreview("?page=settings");

  const paid = page.getByRole("region", { name: "Where you get paid" });
  await expect(paid.getByText("48aaaaaa…ZZZZZZZZ")).toBeVisible();
  await expect(paid.getByText("Not set")).toBeVisible();
  await expect(paid.locator("input")).toHaveCount(0);
  await expect(page.getByRole("button", { name: "Update Pithead" })).toBeVisible();

  const backup = page.getByRole("region", { name: "Backup" });
  await backup.getByRole("button", { name: "Back up now" }).click();
  const dialog = page.getByRole("dialog", { name: "Create a backup" });
  await expect(dialog).toContainText("Blockchains are excluded");
  await dialog.getByRole("button", { name: "Cancel" }).click();
  await expect(dialog).toHaveCount(0);

  await backup.getByRole("button", { name: "Back up now" }).click();
  await dialog.getByRole("button", { name: "Create backup" }).click();
  await expect(backup.getByText("correct-horse-battery-staple-")).toBeVisible();
  const kit = await backup.getByRole("link", { name: "Download kit (.txt)" }).boundingBox();
  const archive = await backup.getByRole("link", { name: "Download archive" }).boundingBox();
  expect(
    Math.max(archive.x - (kit.x + kit.width), archive.y - (kit.y + kit.height)),
  ).toBeGreaterThanOrEqual(8);

  for (const colorScheme of ["light", "dark"]) {
    await page.emulateMedia({ colorScheme });
    expect(
      await page.evaluate(() => document.documentElement.scrollWidth <= window.innerWidth),
    ).toBe(true);
    await page.screenshot({ path: `test-results/settings-${colorScheme}.png`, fullPage: true });
  }
});
