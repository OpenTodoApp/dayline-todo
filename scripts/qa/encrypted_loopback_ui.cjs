// The Python launcher supplies only disposable loopback credentials through stdin.
// Each invocation signs in with a fresh browser profile, including the final read.
const { readFileSync } = require("node:fs");
const assert = require("node:assert/strict");
const { chromium } = require(process.argv[2]);
const { base, password, phrase, phase, edit } = JSON.parse(readFileSync(0, "utf8"));

async function check(browser) {
  assert.match(base, /^http:\/\/127\.0\.0\.1:\d+$/);
  const context = await browser.newContext({ locale: "en-US", serviceWorkers: "block" });
  await context.route("**/*", route => new URL(route.request().url()).origin === base
    ? route.continue() : route.abort());
  const page = await context.newPage();
  page.setDefaultTimeout(15000);
  const field = name => page.getByRole("textbox", { name, exact: true });
  const button = name => page.getByRole("button", { name, exact: true });
  await page.goto(base);
  await field("Email").fill("dayline@example.test");
  await field("Password").fill(password);
  await button("Sign in").click();
  await field("Passphrase").fill(phrase);
  await button("Unlock").click();
  await button("OpenTodo v1.25.1").waitFor();

  const verifying = phase === "verify";
  const title = verifying ? edit.winner : edit.title;
  await page.getByText(title, { exact: true }).click();
  const notes = field("Notes");
  const expected = edit.note;
  await notes.filter({ hasText: expected }).waitFor();
  assert.equal((await notes.innerText()).trim(), expected);
  if (verifying) {
    await button("How: P2").waitFor();
    return;
  }

  const input = page.getByRole("combobox", { name: "Title", exact: true });
  await input.fill(edit.winner);
  const [upload] = await Promise.all([
    page.waitForResponse(reply => {
      if (reply.url() !== base + "/api/v1/sync" || reply.request().method() !== "POST") return false;
      return reply.request().postDataJSON().ops?.some(op =>
        op.entityId === edit.id && op.field === "title" && op.value.startsWith("enc:v1:"));
    }),
    input.press("Tab"),
  ]);
  assert.equal(upload.status(), 200);
  // Opening the editor may group the note conversion and the title into one upload.
  assert.equal((await upload.json()).applied, upload.request().postDataJSON().ops.length);
}

async function run() {
  const browser = await chromium.launch({ headless: true, chromiumSandbox: true });
  try {
    await check(browser);
  } finally {
    await browser.close();
  }
}

run().catch(error => {
  console.error("OpenTodo web UI " + phase + " failed:",
    error.message.replaceAll(password, "[redacted]").replaceAll(phrase, "[redacted]"));
  process.exitCode = 1;
});
