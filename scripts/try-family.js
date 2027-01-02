// The tester's hands: an admin and a member use the real app in two browsers at once, in the US, the UK and India.
// Needs Playwright, a web build made with --dart-define=EMULATOR_HOST=127.0.0.1, and the emulators:
//   WEB=app/build/web firebase emulators:exec --project demo-cartcrew --only auth,firestore,functions 'node scripts/try-family.js'
// FIREBASE_JS may name a folder with the Firebase browser files, for a machine that can't reach gstatic.com.
const { chromium } = require("playwright"), http = require("node:http"), fs = require("node:fs"), path = require("node:path");
const functions = require("node:module").createRequire(path.join(__dirname, "../functions/package.json"));
const { initializeApp } = functions("firebase-admin/app"), { getFirestore, Timestamp } = functions("firebase-admin/firestore");

const WEB = process.env.WEB, OUT = process.env.OUT ?? "family-shots", ONLY = process.env.ONLY, project = "demo-cartcrew";
initializeApp({ projectId: project });
const db = getFirestore();
fs.mkdirSync(OUT, { recursive: true });

const HOMES = {
  US: { label: "United States", dial: "US +1", national: (n) => `512555${3000 + n}`, postalLabel: "ZIP code", postal: "78641", wrong: "1", shops: ["H-E-B", "Costco", "CVS Pharmacy"], unit: "mi", center: [30.57, -97.85], next: "IN" },
  GB: { label: "United Kingdom", dial: "GB +44", national: (n) => `0740012${6000 + n}`, postalLabel: "Postcode", postal: "SW1A 1AA", wrong: "78641", shops: ["Tesco Express", "Sainsbury's", "Boots"], unit: "mi", center: [51.5, -0.14], next: "US" },
  IN: { label: "India", dial: "IN +91", national: (n) => `987656${3000 + n}`, postalLabel: "PIN code", postal: "560001", wrong: "060001", shops: ["DMart", "Reliance Fresh", "Apollo Pharmacy"], unit: "km", center: [12.97, 77.6], next: "GB" },
};
const MIME = { ".js": "text/javascript", ".html": "text/html", ".json": "application/json", ".wasm": "application/wasm" };
const site = http.createServer((q, r) => {
  const u = new URL(q.url, "http://x").pathname;
  if (u === "/__/firebase/init.json") return r.writeHead(200, { "content-type": MIME[".json"] }).end(JSON.stringify({ apiKey: "fake", appId: "1:1:web:1", messagingSenderId: "1", projectId: project, storageBucket: `${project}.appspot.com`, authDomain: "127.0.0.1" }));
  const file = path.join(WEB, path.normalize(u)), found = fs.existsSync(file) && fs.statSync(file).isFile() ? file : path.join(WEB, "index.html");
  r.writeHead(200, { "content-type": MIME[path.extname(found)] ?? "application/octet-stream" }).end(fs.readFileSync(found));
});

const results = [];
class Phone {
  constructor(name, home, page) { Object.assign(this, { name, home, page }); }
  button = (name, o) => this.page.getByRole("button", { name, ...o }).or(this.page.getByRole("checkbox", { name, ...o })).first();
  tap = (name, o) => this.button(name, o).click();
  type = async (label, text) => {
    // Flutter swaps the field for its own when it gains focus, which can drop what was typed first.
    const f = this.page.getByRole("textbox", { name: label }).first();
    for (let i = 0; i < 5; i++) {
      await f.click(); await this.page.waitForTimeout(200); await f.fill(text); await this.page.waitForTimeout(200);
      // A full code is sent by itself, and its field is then gone.
      if ((await f.inputValue({ timeout: 1000 }).catch(() => text)) === text) return;
    }
    throw new Error(`could not type into ${label}`);
  };
  sees = (text, timeout = 30_000) => this.page.getByText(text).or(this.page.getByLabel(text)).first().waitFor({ state: "attached", timeout });
  hides = async (text) => { if (await this.page.getByText(text).or(this.page.getByLabel(text)).count()) throw new Error(`${this.name} should not see ${text}`); };
  tab = (name) => this.page.getByRole("tab", { name }).first().click();
  back = () => this.tap("Back");
  choose = async (field, option) => { await this.tap(field); await this.page.getByRole("menuitem", { name: option }).or(this.page.getByRole("button", { name: option, exact: true })).last().click(); };
  shot = (label) => this.page.screenshot({ path: `${OUT}/${this.home}-${label}.png` });

  async signUp(n) {
    const h = HOMES[this.home], tail = h.national(n).slice(-8);
    await this.tap("Get started");
    if (this.home !== "US") await this.choose(/^Country/, h.dial);
    await this.type("Phone number", h.national(n));
    await this.tap("Text me a code");
    await this.sees(/Enter the code we sent/);
    const { verificationCodes } = await (await fetch(`http://127.0.0.1:9099/emulator/v1/projects/${project}/verificationCodes`)).json();
    await this.type("6-digit code", verificationCodes.filter((c) => c.phoneNumber.endsWith(tail)).at(-1).code);
    await this.sees("What does your family call you?");
    await this.type("Your name", this.name);
    await this.tap("Continue");
    await this.sees("Set up your home");
  }
}

async function family(browser, code) {
  const h = HOMES[code], next = HOMES[h.next];
  const open = async (name) => {
    const context = await browser.newContext({ viewport: { width: 390, height: 844 }, deviceScaleFactor: 2 });
    if (process.env.FIREBASE_JS) await context.route(/gstatic\.com\/firebasejs/, (r) => r.fulfill({ contentType: MIME[".js"], path: path.join(process.env.FIREBASE_JS, path.basename(new URL(r.request().url()).pathname)) }));
    const page = await context.newPage();
    page.setDefaultTimeout(20_000);
    await page.goto("http://127.0.0.1:8899/");
    await page.addStyleTag({ content: ".firebase-emulator-warning { display: none }" }); // it covers the tabs
    return new Phone(name, code, page);
  };
  const mum = await open("Mum"), kid = await open("Kid");
  const step = async (name, run) => {
    try { await run(); results.push([code, name, "PASS"]); console.log(`PASS ${code} ${name}`); return true; } catch (e) {
      results.push([code, name, "FAIL", e.message.split("\n")[0]]);
      console.log(`FAIL ${code} ${name}: ${e.message.slice(0, 600)}`);
      for (const p of [mum, kid]) { await p.shot(`FAIL-${p.name}-${results.length}`); console.log(`${p.name} sees:\n${(await p.page.locator("flt-semantics-host").ariaSnapshot().catch(() => "")).slice(0, 2500)}`); }
      return false;
    }
  };
  const must = async (name, run) => { if (!(await step(name, run))) throw new Error("stopped"); };

  await must("sign up by phone", () => Promise.all([mum.signUp(1), kid.signUp(2)]));
  await must("create a home, with the postal code checked", async () => {
    await mum.tap("Create a new home");
    await mum.type("Home name", "Test Home");
    if (code !== "US") await mum.choose(/^Country/, h.label);
    await mum.type(h.postalLabel, h.wrong);
    await mum.tap("Create home");
    await mum.sees(/doesn't look right/);
    await mum.type(h.postalLabel, h.postal);
    await mum.tap("Create home");
    await mum.sees(/All stocked up/);
  });
  await must("join with the home code as a member", async () => {
    const home = (await db.collection("households").where("country", "==", code).get()).docs[0];
    await kid.type("6-character code", home.get("backupCode") === "AAAAAA" ? "BBBBBB" : "AAAAAA");
    await kid.tap("Join with code");
    await kid.sees(/No home uses that code/);
    await kid.hides(/\[\d{3}\]/); // the web SDK adds the HTTP status to messages
    await kid.type("6-character code", home.get("backupCode"));
    await kid.tap("Join with code");
    await kid.sees(/All stocked up/);
  });
  await step("a member sees no admin buttons, an admin does", async () => {
    await mum.tab(/Family/); await kid.tab(/Family/);
    await mum.sees("Invite by phone"); await mum.sees("Edit home"); await mum.sees("Manage Kid");
    await kid.sees(/Members \(2 of 15\)/);
    await kid.hides("Invite by phone"); await kid.hides("Edit home"); await kid.hides("Manage Mum");
    await mum.shot("family-admin"); await kid.shot("family-member");
    await mum.tab(/Stores/); await kid.tab(/Stores/);
  });
  await must("add an item at a local shop found on the map", async () => {
    await mum.tap("Add item");
    await mum.type("What do you need?", "Bread");
    await mum.tap("More stores");
    await mum.tap(`Find stores near ${h.postal}`);
    await mum.sees(new RegExp(h.shops[2]));
    await mum.shot("local-shops");
    await mum.tap(new RegExp(h.shops[0]));
    await mum.tap("Add to list");
    await mum.sees(new RegExp(`${h.shops[0]} · [\\d.]+ ${h.unit}`));
  });
  await must("the other phone sees it at once, and buys it", async () => {
    await kid.sees(new RegExp(`${h.shops[0]} · [\\d.]+ ${h.unit}`));
    await kid.tap("Shop now");
    await kid.sees(/Added by Mum/);
    await kid.tap("Bought", { exact: true });
    await kid.sees(/Nothing left at/);
    await kid.back();
    await mum.tab(/Home Stock/);
    await mum.sees(/Bought by Kid/);
    await mum.shot("home-stock");
  });
  await must("running low puts it back on the list", async () => {
    await mum.tap("Running low");
    await mum.tab(/Stores/);
    await kid.sees(/1 item/);
  });
  await step("with no signal the list still works, and catches up afterwards", async () => {
    await kid.tap("Shop now");
    await kid.sees(/Added by Mum/);
    await kid.page.context().setOffline(true);
    await kid.sees(/Offline — changes sync automatically/);
    await kid.tap("Bought", { exact: true });
    await kid.sees(/Pending 1/);
    await kid.shot("offline");
    await kid.page.context().setOffline(false);
    await kid.sees("Synced", 40_000);
    await mum.sees(/All stocked up/);
    await kid.back();
  });
  const put = async (p, name, shop) => {
    await p.tab(/Stores/);
    await p.tap("Add item");
    await p.type("What do you need?", name);
    await p.tap("More stores");
    await p.sees("Any store");
    // The shops can appear a moment after the sheet, so give them time before searching.
    if (!(await p.button(new RegExp(shop)).first().waitFor({ timeout: 3000 }).then(() => true, () => false))) await p.tap(`Find stores near ${h.postal}`);
    await p.tap(new RegExp(shop));
    await p.tap("Add to list");
  };
  await step("two people asking for the same thing get one entry with both names", async () => {
    await put(mum, "Milk", h.shops[0]);
    await kid.sees(/1 item/);
    await put(kid, "Milk", h.shops[0]);
    await kid.sees(/already on the list for/);
    await mum.tap("Shop now");
    await mum.sees(/Added by (you and Kid|Kid and you)/);
    await mum.shot("same-item");
    await mum.tap(/^All/);
    await mum.sees(/Added by (you and Kid|Kid and you)/);
    await mum.shot("same-item-all");
    const shown = await mum.page.locator("flt-semantics-host").ariaSnapshot();
    if ((shown.match(/Added by/g) ?? []).length !== 1) throw new Error(`Milk should show once:\n${shown}`);
    await mum.tap(/^To buy/);
  });
  await step("the same thing for another shop asks first", async () => {
    await put(kid, "Milk", h.shops[1]);
    await kid.sees("Already on another list");
    await kid.shot("another-list");
    await kid.tap(`Keep at ${h.shops[0]}`);
    await kid.sees(/already on the list for/);
  });
  await step("not here: it moves to another shop", async () => {
    await put(kid, "Eggs", h.shops[1]);
    await mum.tap(/Not here/);
    await mum.shot("not-here");
    await mum.tap(new RegExp(h.shops[1]));
    await mum.sees(/Nothing left at/);
    await mum.back();
    await mum.sees(/2 items/);
  });
  await step("bought at both shops, then not available anywhere", async () => {
    await put(kid, "Milk", h.shops[0]);
    await kid.tap("Buy it at both");
    await mum.sees(/1 item(?!s)/);
    await mum.sees(/2 items/);
    await mum.tap("Shop now"); // the nearest shop comes first
    await mum.tap(/Not here/);
    await mum.tap("Not available anywhere");
    await mum.sees(/Nothing left at/);
    await mum.back();
    await mum.tap(/^1 Unavailable/);
    await mum.sees(/^Milk/);
    await mum.shot("unavailable");
    await mum.back();
  });
  await step("added and bought with no signal while someone else added it too", async () => {
    await kid.page.context().setOffline(true);
    await put(kid, "Ghee", h.shops[0]);
    await put(mum, "Ghee", h.shops[0]);
    await kid.tap("Shop now");
    await kid.tap("Bought", { exact: true });
    await kid.page.context().setOffline(false);
    await kid.sees("Synced", 40_000);
    await kid.back();
    await mum.tab(/Home Stock/);
    await mum.sees(/Ghee/);
    await mum.shot("same-item-offline");
  });
  await step("something in stock at home is pointed out, and can still be added", async () => {
    await kid.tab(/Stores/);
    await kid.tap("Add item");
    await kid.type("What do you need?", "Bread");
    await kid.sees(/Already In Stock at Home.*Bought by (you|Kid)/);
    await kid.shot("in-stock");
    await kid.tap("More stores");
    await kid.tap(new RegExp(h.shops[1]));
    await kid.tap("Add to list");
    await kid.sees(/Added Bread to/);
  });
  await step("a shop's list keeps similar things together, in shop order", async () => {
    await kid.page.getByRole("group", { name: new RegExp(h.shops[1]) }).getByRole("button", { name: "Shop now" }).click();
    await kid.sees("Bread & bakery · 1");
    await kid.shot("aisles");
    const shown = await kid.page.locator("flt-semantics-host").ariaSnapshot();
    const at = ["Milk, eggs & dairy · 2", "Eggs Added by", "Milk Added by", "Bread & bakery · 1", "Bread Added by"].map((x) => shown.indexOf(x));
    if (at.some((x, i) => x < 0 || x < at[i - 1])) throw new Error(`wrong order ${at}:\n${shown}`);
    await kid.back();
  });
  await step("a product search that fails says so, and trying again shows the shops that sell it", async () => {
    await kid.tab(/Stores/);
    await kid.tap("Search a product in every shop");
    await kid.type(/Search for a product/, "banana");
    await kid.sees(/We couldn't search the shops just now/); // Gemini can't be asked here, so the answer is filled in from now on
    const shop = (i) => ({ name: h.shops[i], category: "supermarket", distanceMeters: 1000 * (i + 1) });
    const products = [{ name: "Bananas", category: "groceries", details: "Sold loose or as a bunch", emoji: "🍌", units: ["piece", "kg"], sizes: [], stores: [
      { ...shop(0), id: `osm_${code}_0` }, { ...shop(2), placeId: `osm_${code}_2`, source: "osm", lat: h.center[0], lng: h.center[1] },
    ] }];
    await kid.page.route(/searchProducts/, (r) => r.request().method() === "OPTIONS" ? r.fallback() : r.fulfill({ headers: { "access-control-allow-origin": "*" }, json: { result: { products } } }));
    await kid.tap("Try again");
    await kid.sees(/Shops that usually sell it/);
    await kid.shot("search");
  });
  await step("an amount is added at a shop from the search, and the family sees it", async () => {
    await kid.tap(new RegExp(`Bananas[^]*${h.shops[2]}`));
    await kid.sees("How much?");
    await kid.tap("kg");
    await kid.tap("More");
    await kid.shot("amount");
    await kid.tap(`Add 2 kg to ${h.shops[2]}`);
    await kid.sees(/On the list · 2 kg/);
    await kid.tap(new RegExp(`Bananas[^]*${h.shops[0]}`));
    await kid.tap(`Add 1 piece to ${h.shops[0]}`);
    await kid.sees("Already on another list");
    await kid.tap(`Keep at ${h.shops[2]}`);
    await kid.sees(/2 kg \+ 1 piece/);
    await kid.back();
    await mum.tab(/Stores/);
    await mum.sees(new RegExp(`${h.shops[2]}[^]*Bananas`));
  });
  await step("the activity list says who did what", async () => {
    await mum.tap(/^Activity/);
    await mum.sees(new RegExp(`Kid bought Bread at ${h.shops[0]}`));
    await mum.back();
  });
  await step("making someone an admin gives them the buttons at once", async () => {
    await mum.tab(/Family/); await kid.tab(/Family/);
    await mum.tap("Manage Kid");
    await mum.page.getByRole("menuitem", { name: "Make admin" }).click();
    await kid.sees("Invite by phone");
  });
  await step(`after moving the home to ${next.label}, the search finds its shops`, async () => {
    await mum.tab(/Family/);
    await mum.tap("Edit home");
    await mum.choose(/^Country/, next.label);
    await mum.type(next.postalLabel, next.postal);
    await mum.tap("Save");
    await mum.sees("Invite by phone");
    await mum.tab(/Stores/);
    await mum.sees(next.postal);
    await mum.tap("Add item");
    await mum.shot("after-moving");
    await mum.tap("More stores");
    await mum.tap(`Find stores near ${next.postal}`);
    for (const s of next.shops) await mum.sees(new RegExp(s));
    await mum.shot("after-moving-search");
  });
  await step(`after moving, the old ${h.label} shop is no longer offered`, () => mum.hides(new RegExp(h.shops[0])));
  await step("a second home has its own empty list, and switching back shows the first", async () => {
    const list = async (home) => { await mum.tab(/Family/); await mum.tap("Switch or add a home"); await mum.sees("Your homes"); await mum.shot("homes"); await mum.tap(home); };
    while (await mum.button("Dismiss").count()) { await mum.tap("Dismiss"); await mum.page.waitForTimeout(600); }
    await list(/Add another home/);
    await mum.tap("Create a new home");
    await mum.type("Home name", "Second Home");
    await mum.type(next.postalLabel, next.postal);
    await mum.tap("Create home");
    await mum.sees(/Second Home/);
    await mum.tab(/Stores/);
    await mum.sees(/All stocked up/);
    await mum.shot("second-home");
    await list(/Test Home/);
    await mum.sees("Kid");
    await kid.hides(/Second Home/);
  });
  for (const p of [mum, kid]) await p.page.context().close();
}

(async () => {
  await new Promise((done) => site.listen(8899, "127.0.0.1", done));
  await fetch(`http://127.0.0.1:8080/emulator/v1/projects/${project}/databases/(default)/documents`, { method: "DELETE" });
  await fetch(`http://127.0.0.1:9099/emulator/v1/projects/${project}/accounts`, { method: "DELETE" });
  for (const [country, { postal, center: [lat, lng], shops }] of Object.entries(HOMES)) {
    await db.doc(`storeCache/v2_${country}_${postal.replace(/\s/g, "")}_12000`).set({
      country, postalCode: postal, radiusMeters: 12000, center: { lat, lng }, expiresAt: Timestamp.fromMillis(Date.now() + 3_600_000),
      stores: shops.map((name, i) => ({ placeId: `osm_${country}_${i}`, name, category: "supermarket", source: "osm", lat: lat + (i + 1) / 100, lng })),
    });
  }
  // Gemini can't be asked here, so its answers are filled in.
  const stockId = (name) => require("node:crypto").createHash("sha256").update(name).digest("hex").slice(0, 24); // as in functions/src/common.ts
  for (const [name, aisle, emoji] of [["milk", "dairy", "🥛"], ["eggs", "dairy", "🥚"], ["ghee", "dairy", "🧈"], ["bread", "bakery", "🍞"]]) await db.doc(`aisles/${stockId(name)}`).set({ aisle, emoji });
  const browser = await chromium.launch();
  await Promise.all(Object.keys(HOMES).filter((c) => !ONLY || ONLY === c).map((c) => family(browser, c).catch((e) => { if (e.message !== "stopped") throw e; })));
  await browser.close();
  fs.writeFileSync(`${OUT}/results.json`, JSON.stringify(results, null, 1));
  const failed = results.filter((r) => r[2] === "FAIL").length;
  console.log(`${results.length - failed} passed, ${failed} failed`);
  process.exit(failed ? 1 : 0);
})().catch((e) => { console.error(e); process.exit(1); });
