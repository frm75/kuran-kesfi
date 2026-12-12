/**
 * Iletisim duman testleri — gonderilemeyen postanin yeniden denenmesi.
 *
 * Sessizce yanlis calisabilecek iki yer:
 *
 *   1. ZAMANLAMA — vade hesabi yanlissa mesaj ya hic denenmez (kimse hata
 *      almaz, posta gelmez) ya da dakikada bir denenir (SMTP kotasi biter).
 *   2. DEPO — deneme sayaci artmazsa "birakma" siniri hic calismaz.
 *
 * Calistirma:  pnpm --filter @kuran/iletisim test:smoke
 *
 * Depo GECICI bir SQLite dosyasinda denenir; canli veritabanina dokunulmaz.
 */

import assert from "node:assert/strict";
import { mkdtempSync, rmSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { after, test } from "node:test";

import { FIRST_ATTEMPT_GRACE_MS, MAX_ATTEMPTS, isRetryDue, retryDelayMs } from "../retry.js";

let group = "";

/** Sonraki denetimlerin adına ön ek olur; raporda hangi bölümün düştüğü görünür. */
function section(title: string): void {
  group = title;
}

function check(label: string, ok: boolean): void {
  test(group === "" ? label : `${group} › ${label}`, () => {
    assert.ok(ok, label);
  });
}

const MINUTE = 60_000;
const t0 = Date.parse("2026-12-12T10:00:00.000Z");
const iso = (ms: number): string => new Date(ms).toISOString();

section("aralik");
check("ilk basarisizliktan sonra 5 dk", retryDelayMs(1) === 5 * MINUTE);
check("aralik her denemede uzar", retryDelayMs(2) > retryDelayMs(1) && retryDelayMs(5) > retryDelayMs(4));
check("ust sinir 24 saat", retryDelayMs(7) === 1440 * MINUTE && retryDelayMs(50) === 1440 * MINUTE);
check("gecersiz sayi ilk araliga duser", retryDelayMs(0) === 5 * MINUTE);

section("vade");
const failedOnce = { attempts: 1, lastAttemptAt: iso(t0), createdAt: iso(t0) };
check("bir kez dusen, 4 dk sonra denenmez", !isRetryDue(failedOnce, t0 + 4 * MINUTE));
check("bir kez dusen, 5 dk sonra denenir", isRetryDue(failedOnce, t0 + 5 * MINUTE));
const failedThrice = { attempts: 3, lastAttemptAt: iso(t0), createdAt: iso(t0 - 80 * MINUTE) };
check("uc kez dusen, 59 dk sonra denenmez", !isRetryDue(failedThrice, t0 + 59 * MINUTE));
check("uc kez dusen, 60 dk sonra denenir", isRetryDue(failedThrice, t0 + 60 * MINUTE));
const exhausted = { attempts: MAX_ATTEMPTS, lastAttemptAt: iso(t0), createdAt: iso(t0) };
check("deneme hakki biten bir daha denenmez", !isRetryDue(exhausted, t0 + 365 * 1440 * MINUTE));
const neverTried = { attempts: 0, lastAttemptAt: null, createdAt: iso(t0) };
check("ilk denemesi suren taze mesaja dokunulmaz", !isRetryDue(neverTried, t0 + FIRST_ATTEMPT_GRACE_MS - 1));
check("hic denenmemis eski mesaj denenir", isRetryDue(neverTried, t0 + FIRST_ATTEMPT_GRACE_MS));

// Depo: config.ts FORM_DB_PATH'i ICE AKTARILIRKEN okur; once ortam, sonra import.
const dir = mkdtempSync(join(tmpdir(), "kuran-iletisim-test-"));
process.env.FORM_DB_PATH = join(dir, "test.sqlite");
after(() => {
  rmSync(dir, { recursive: true, force: true });
});
const store = await import("../store.js");

section("depo");
const id = store.saveMessage({ kind: "oneri", verseRef: "2:255", name: null, email: null, body: "deneme" });
const fresh = store.unsentMessages().find((item) => item.id === id);
check("yeni mesaj gonderilmemis ve denenmemis", fresh?.attempts === 0 && fresh.lastAttemptAt === null);
check("mesaj govdesi geri okunur", fresh?.message.body === "deneme" && fresh.message.verseRef === "2:255");

store.recordMailResult(id, "SMTP kapali");
const failed = store.unsentMessages().find((item) => item.id === id);
check("basarisizlik sayaci artirir", failed?.attempts === 1 && failed.lastAttemptAt !== null);

for (let n = 1; n < MAX_ATTEMPTS; n += 1) store.recordMailResult(id, "SMTP kapali");
check("hak bitince listeden duser", !store.unsentMessages().some((item) => item.id === id));
check("birakilan sayilir", store.abandonedCount() === 1);
check("gonderilemeyen sayisinda kalir", store.unsentCount() === 1);

const id2 = store.saveMessage({ kind: "iletisim", verseRef: null, name: "A", email: null, body: "ikinci" });
store.recordMailResult(id2, "gecici");
store.recordMailResult(id2, null);
check("sonradan giden mesaj listeden cikar", !store.unsentMessages().some((item) => item.id === id2));
check("giden mesaj sayilmaz", store.unsentCount() === 1);
