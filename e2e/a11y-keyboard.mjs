/**
 * A11y + keyboard E2E — locks in the accessibility quick wins (DESIGN §6.26
 * item 11; platform-design-skills web/ipados packs): accessible names on every
 * control, aria-label on icon-only buttons, labeled dialogs, canvas role="img"
 * hook, keyboard operability (book cards, 1-0 tool keys, C/L/S mode toggles,
 * Ctrl+Z/Y undo/redo, Escape), visible focus ring, shortcut discoverability.
 *
 * Check order: shelf (names, dialog, keyboard-open) → editor (canvas hook,
 * shortcuts, pixel-exact undo/redo, focus ring, export dialog) → storage page.
 */
import { chromium } from "playwright-core";
import { existsSync } from "node:fs";

const BROWSER_CANDIDATES = [
  process.env.GPEN_E2E_BROWSER,
  "/usr/bin/microsoft-edge",
  "/usr/bin/brave-browser",
  "/usr/bin/vivaldi-stable",
  "/usr/bin/google-chrome",
  "/usr/bin/chromium",
].filter(Boolean);

const failures = [];
function check(name, ok, detail = "") {
  if (ok) console.log(`  PASS  ${name}`);
  else { failures.push(name); console.log(`  FAIL  ${name}${detail ? ` — ${detail}` : ""}`); }
}

// Accessible name (WCAG 4.1.2 baseline): visible text, else aria-label/labelledby,
// else implicit <label> wrap, else title. Empty => unnamed.
const NAME_FN = `(el) => {
  const t = (el.textContent || "").trim();
  if (t) return t;
  if (el.getAttribute("aria-label")) return el.getAttribute("aria-label");
  if (el.getAttribute("aria-labelledby")) return "#labelledby";
  if (el.closest("label")) return "#implicit-label";
  return (el.getAttribute("title") || "").trim();
}`;

export async function runSpec({ url }) {
  failures.length = 0;
  const exe = BROWSER_CANDIDATES.find((b) => existsSync(b));
  if (!exe) throw new Error("no Chromium-family browser found (set GPEN_E2E_BROWSER)");
  console.log(`A11y/Keyboard E2E browser: ${exe}`);
  const browser = await chromium.launch({ executablePath: exe, headless: true, args: ["--no-sandbox"] });
  try {
    const context = await browser.newContext({ viewport: { width: 1280, height: 900 } });
    const page = await context.newPage();
    await page.goto(url);
    await page.waitForSelector("#shelf h1");

    // ---------- 1. shelf: accessible names ----------
    const shelfNames = await page.evaluate(`(() => {
      const name = ${NAME_FN};
      const els = [...document.querySelectorAll("#shelf button, #shelf input, #shelf summary, #shelf a")];
      return els.filter((el) => !name(el)).map((el) => el.outerHTML.slice(0, 80));
    })()`);
    check("shelf: every control has an accessible name", shelfNames.length === 0, JSON.stringify(shelfNames));

    // ---------- 2. new-book modal: dialog semantics + focus + keyboard ----------
    await page.click(".newbook");
    await page.waitForSelector(".modal");
    await page.waitForTimeout(100); // autoFocus settles
    const dlg = await page.evaluate(() => {
      const m = document.querySelector(".modal");
      return { role: m.getAttribute("role"), modal: m.getAttribute("aria-modal"),
        label: m.getAttribute("aria-label"), focusInside: !!m.contains(document.activeElement),
        activeTag: document.activeElement?.tagName ?? "" };
    });
    check("new-book modal: role=dialog + aria-modal + label",
      dlg.role === "dialog" && dlg.modal === "true" && !!dlg.label, JSON.stringify(dlg));
    check("new-book modal: focus moves inside on open (autoFocus)",
      dlg.focusInside && dlg.activeTag === "INPUT", JSON.stringify(dlg));
    const inputName = await page.evaluate(`(() => {
      const i = document.querySelector(".modal input[type=text]");
      return (${NAME_FN})(i);
    })()`);
    check("modal title input: programmatically labeled (not placeholder-only)", !!inputName, inputName);

    await page.evaluate(() => {
      [...document.querySelectorAll(".modal button")].find((b) => b.textContent === "Cancel").focus();
    });
    await page.keyboard.press("Enter");
    await page.waitForSelector(".modal", { state: "detached" });
    check("modal: Cancel operable via keyboard (Enter)", true);

    // ---------- 3. create a book, go back, keyboard-open it ----------
    await page.click(".newbook");
    await page.fill(".modal input[type=text]", "A11y Keyboard");
    await page.click('[data-template="single"]');
    await page.click("[data-create]");
    await page.waitForSelector("#editor");
    await page.waitForFunction(() => !!window.__gpen);
    await page.click("#topbar button"); // ← Library
    await page.waitForSelector("#shelf h1");

    const card = await page.evaluate(() => {
      const el = document.querySelector("[data-book-id]");
      return { role: el.getAttribute("role"), tab: el.tabIndex, label: el.getAttribute("aria-label") ?? "",
        delLabel: el.querySelector(".del")?.getAttribute("aria-label") ?? "" };
    });
    check("book card: keyboard-operable (role=button, tabIndex=0, labeled)",
      card.role === "button" && card.tab === 0 && !!card.label, JSON.stringify(card));
    check("book delete: icon-only button carries aria-label", card.delLabel.length > 0, card.delLabel);

    await page.focus("[data-book-id]");
    await page.keyboard.press("Enter");
    await page.waitForSelector("#editor");
    check("book card: Enter opens the book", true);

    // ---------- 4. canvas hook + overflow label ----------
    const cv = await page.evaluate(() => {
      const c = document.getElementById("view");
      return { role: c.getAttribute("role"), label: c.getAttribute("aria-label") ?? "",
        ov: document.querySelector("[data-overflow-toggle]")?.getAttribute("aria-label") ?? "" };
    });
    check("main canvas: role=img + description hook", cv.role === "img" && !!cv.label, JSON.stringify(cv));
    check("overflow toggle: aria-label present", cv.ov.length > 0, cv.ov);

    // ---------- 5. keyboard: tool keys 1-0 (draw mode) ----------
    const blur = () => page.evaluate(() => {
      if (document.activeElement instanceof HTMLElement) document.activeElement.blur();
    });
    const activeTool = () => page.evaluate(() =>
      document.querySelector("#tool-palette [data-tool].active")?.getAttribute("data-tool") ?? "");
    await blur();
    await page.keyboard.press("2");
    check("key 2 picks the second tool (pencil)", (await activeTool()) === "core.pencil", await activeTool());
    await page.keyboard.press("0");
    check("key 0 picks the last tool (stamp)", (await activeTool()) === "core.stamp", await activeTool());
    await page.keyboard.press("1");
    check("key 1 picks the first tool (pen)", (await activeTool()) === "core.pen", await activeTool());

    // ---------- 6. keyboard: C/L/S mode toggles ----------
    const modeActive = (word) => page.evaluate((w) => {
      const b = [...document.querySelectorAll("#tool-palette button")]
        .find((x) => x.classList.contains("active") && x.textContent.includes(w));
      return b?.textContent ?? "";
    }, word);
    await page.keyboard.press("c");
    check("key c toggles Cells mode", (await modeActive("Cells")).includes("Cells"), await modeActive("Cells"));
    await page.keyboard.press("c");
    check("key c again toggles back to Draw", (await modeActive("Draw")).includes("Draw"), await modeActive("Draw"));
    await page.keyboard.press("l");
    check("key l toggles Letter mode", (await modeActive("Letter")).includes("Letter"), await modeActive("Letter"));
    await page.keyboard.press("l");
    await page.keyboard.press("s");
    check("key s toggles Select mode", (await modeActive("Select")).includes("Select"), await modeActive("Select"));
    await page.keyboard.press("s");
    check("key s again toggles back to Draw", (await modeActive("Draw")).includes("Draw"), await modeActive("Draw"));

    // ---------- 7. keyboard undo/redo round-trip (pixel-exact) ----------
    const frame = () => page.evaluate(() => window.__gpen?.drawFrame?.());
    const snap = async () => {
      await frame();
      await page.evaluate(() => new Promise((r) =>
        requestAnimationFrame(() => requestAnimationFrame(r))));
      return page.evaluate(() => document.getElementById("view").toDataURL());
    };
    const stableSnap = async () => { // wait until the canvas stops changing (initial render settles)
      let prev = "", cur = "";
      for (let i = 0; i < 12; i++) {
        prev = cur; cur = await snap();
        if (prev && prev === cur) return cur;
        await page.waitForTimeout(120);
      }
      return cur;
    };
    const box = await page.locator("#view").boundingBox();
    const before = await stableSnap();
    await page.mouse.move(box.x + box.width * 0.3, box.y + box.height * 0.4);
    await page.mouse.down();
    for (let i = 1; i <= 6; i++) {
      await page.mouse.move(box.x + box.width * (0.3 + i * 0.05), box.y + box.height * (0.4 + i * 0.02));
    }
    await page.mouse.up();
    const drawn = await snap();
    check("mouse stroke changes the canvas", drawn !== before);
    await page.keyboard.press("Control+z");
    const undone = await snap();
    check("Ctrl+Z restores the pre-stroke canvas (pixel-exact)", undone === before);
    await page.keyboard.press("Control+y");
    const redone = await snap();
    check("Ctrl+Y reapplies the stroke", redone === drawn);

    // ---------- 8. visible focus ring + shortcut discoverability ----------
    await blur();
    await page.keyboard.press("Tab");
    const focus = await page.evaluate(() => {
      const el = document.activeElement;
      const cs = getComputedStyle(el);
      return { tag: el.tagName, text: (el.textContent || "").trim().slice(0, 20),
        outlineW: parseFloat(cs.outlineWidth) || 0, outlineStyle: cs.outlineStyle };
    });
    check("Tab moves focus and shows a visible ring",
      focus.tag === "BUTTON" && focus.outlineStyle !== "none" && focus.outlineW >= 1, JSON.stringify(focus));
    const tips = await page.evaluate(() => {
      const btns = [...document.querySelectorAll("#toolbar button")];
      return { undo: btns.find((b) => b.textContent === "Undo")?.title ?? "",
        redo: btns.find((b) => b.textContent === "Redo")?.title ?? "" };
    });
    check("undo/redo advertise their shortcuts (title)",
      tips.undo.includes("Ctrl+Z") && tips.redo.includes("Ctrl"), JSON.stringify(tips));

    // ---------- 9. export dialog: labeled + Escape closes ----------
    await page.click("[data-export]");
    await page.waitForSelector(".modal");
    const exp = await page.evaluate(() => {
      const m = document.querySelector(".modal");
      return { role: m.getAttribute("role"), label: m.getAttribute("aria-label") ?? "" };
    });
    check("export modal: role=dialog + label", exp.role === "dialog" && exp.label === "Export", JSON.stringify(exp));
    await page.keyboard.press("Escape");
    await page.waitForSelector(".modal", { state: "detached" });
    check("Escape closes the export modal", true);

    // ---------- 10. storage page: accessible names ----------
    await page.goto(url + "#/storage");
    await page.waitForSelector("[data-add-storage]");
    const stNames = await page.evaluate(`(() => {
      const name = ${NAME_FN};
      const els = [...document.querySelectorAll("button, input, select, summary")]
        .filter((el) => el.getClientRects().length > 0);
      return els.filter((el) => !name(el)).map((el) => el.outerHTML.slice(0, 80));
    })()`);
    check("storage page: every visible control has an accessible name",
      stNames.length === 0, JSON.stringify(stNames));
  } finally {
    await browser.close();
  }

  if (failures.length) throw new Error(`${failures.length} check(s) failed: ${failures.join("; ")}`);
  console.log("A11y/Keyboard E2E: all checks passed");
}