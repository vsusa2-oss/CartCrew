import { logger } from "firebase-functions";
import sharp from "sharp";
import { FieldValue, db } from "./common.js";
import { google } from "./plan.js";

const SCENE = "Advertising photograph, realistic, soft warm studio light. A large reusable fabric shopping bag in deep leaf green (#0B6B47), completely plain with no print, stands upright facing straight at the camera on a light oak kitchen table. It overflows with everyday family groceries: a small bunch of yellow and white flowers, leafy spinach, fresh coriander, a baguette, bananas, tomatoes on the vine, a plain glass bottle of milk. On the table around it: a bowl of red tomatoes and limes, a small brass bowl of turmeric, mangoes, a tray of eggs, strawberries. The wall behind is a smooth plain warm marigold yellow. No text, letters, labels, logos, brands, alcohol, people or hands.";
const TALL = "Tall portrait framing for a phone: the top 40 percent is only the empty plain wall, the bag is centred in the lower middle and about 70 percent of the width, and the table fills the bottom quarter.";
const WIDE = "Wide framing: the bag and all the groceries are in the right half, and the left half is only the empty plain wall and bare table.";

/** Draws the welcome page's pictures once. A person picks them, they go into the app, and this file is removed again. */
export async function drawWelcome() {
  if (process.env.FIRESTORE_EMULATOR_HOST) return; // never from tests
  for (const [name, aspectRatio, where] of [["tall1", "9:16", TALL], ["tall2", "9:16", TALL], ["wide", "16:9", WIDE]]) {
    const ref = db.doc(`pictures/welcome-${name}`);
    if ((await ref.get()).exists) continue;
    const res = await fetch(`https://aiplatform.googleapis.com/v1/projects/${process.env.GCLOUD_PROJECT}/locations/global/publishers/google/models/gemini-3.1-flash-image:generateContent`, {
      method: "POST", signal: AbortSignal.timeout(85_000), headers: { Authorization: `Bearer ${await google.token()}`, "Content-Type": "application/json" },
      body: JSON.stringify({ contents: [{ role: "user", parts: [{ text: `${SCENE} ${where}` }] }], generationConfig: { responseModalities: ["TEXT", "IMAGE"], imageConfig: { aspectRatio, imageSize: "2K" } } }),
    }).catch((e) => e as Error);
    const data = res instanceof Error ? null : ((await res.json()) as any).candidates?.[0]?.content?.parts?.find((p: any) => p.inlineData?.data && !p.thought)?.inlineData.data;
    if (!data) { logger.warn("No welcome picture yet", { error: res instanceof Error ? String(res) : res.status }); continue; }
    const bytes = await sharp(Buffer.from(data, "base64")).resize(1920, 1920, { fit: "inside" }).jpeg({ quality: 80 }).toBuffer();
    await ref.set({ credit: "", bytes, version: 0, at: FieldValue.serverTimestamp() });
  }
}
