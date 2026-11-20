/**
 * Saklama suresi kontrolu: FORM_DB_PATH gecici dosyaya verilir.
 * Calistir: pnpm --filter @kuran/iletisim test
 */
import { mkdtempSync, rmSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import assert from "node:assert/strict";

const dir = mkdtempSync(join(tmpdir(), "iletisim-check-"));
process.env.FORM_DB_PATH = join(dir, "t.db");

try {
  const { purgeOld, saveMessage, SAKLAMA_GUN } = await import("./store.js");
  const Database = (await import("better-sqlite3")).default;
  const raw = new Database(process.env.FORM_DB_PATH);
  const DAY = 24 * 60 * 60 * 1000;
  const ins = raw.prepare(
    "INSERT INTO message (created_at, kind, body) VALUES (?, 'iletisim', ?)",
  );
  ins.run(new Date(Date.now() - 91 * DAY).toISOString(), "eski");
  ins.run(new Date(Date.now() - 1 * DAY).toISOString(), "yeni");
  assert.equal(SAKLAMA_GUN, 90);
  assert.equal(purgeOld(), 1);
  const left = raw.prepare("SELECT body FROM message").all() as { body: string }[];
  assert.deepEqual(left.map((r) => r.body), ["yeni"]);
  // saveMessage oncesi de temizler
  ins.run(new Date(Date.now() - 100 * DAY).toISOString(), "cok eski");
  saveMessage({ kind: "iletisim", verseRef: null, name: null, email: null, body: "taze" });
  const after = raw.prepare("SELECT body FROM message ORDER BY id").all() as { body: string }[];
  assert.deepEqual(after.map((r) => r.body), ["yeni", "taze"]);
  console.log("store.check: OK");
} finally {
  rmSync(dir, { recursive: true, force: true });
}
