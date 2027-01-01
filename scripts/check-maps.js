// Asks the real map service for shops at postal codes in each country, written the ways people write them.
// Run inside the Firestore emulator, after `npm run build` in functions: firebase emulators:exec --project demo-cartcrew --only firestore 'node scripts/check-maps.js'
process.env.GCLOUD_PROJECT ??= "demo-cartcrew";
process.env.PLACES_API_KEY = "unset";
const { lookupStores } = require("../functions/lib/stores.js");
const PLACES = [["US", "78641"], ["US", "78641-1234"], ["US", "10001"], ["GB", "SW1A 1AA"], ["GB", "sw1a1aa"], ["GB", "M1 1AE"], ["IN", "560001"], ["IN", "560 001"], ["IN", "400001"]];
(async () => {
  let failed = 0;
  for (const [country, postalCode] of PLACES) {
    let line;
    for (let tries = 0; tries < 3; tries++) {
      await new Promise((r) => setTimeout(r, 2000 + tries * 8000)); // the map service is free and shared, so go slowly
      try {
        const { stores } = await lookupStores("tester", { country, postalCode, radiusMeters: 12000 });
        line = `${stores.length ? "PASS" : "FAIL"} ${country} ${postalCode}: ${stores.length} shops, ${stores.slice(0, 6).map((s) => `${s.name} ${(s.distanceMeters / 1000).toFixed(1)} km`).join(", ")}`;
        break;
      } catch (e) {
        line = `FAIL ${country} ${postalCode}: ${e.message}`;
        if (e.code !== "unavailable") break;
      }
    }
    failed += line.startsWith("FAIL");
    console.log(line);
  }
  process.exit(failed ? 1 : 0);
})();
