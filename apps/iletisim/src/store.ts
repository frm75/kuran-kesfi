import { mkdirSync } from "node:fs";
import { dirname } from "node:path";
import Database from "better-sqlite3";
import { config } from "./config.js";
import { MAX_ATTEMPTS } from "./retry.js";
import type { RetryState } from "./retry.js";

/**
 * Mesaj deposu — SQLite.
 *
 * ## Neden veritabani da var, sadece mail degil
 *
 * Mail gonderimi bir gun sessizce bozulur: sifre degisir, kota dolar, alici
 * sunucu reddeder. O gun form "gonderildi" der ve mesaj hicbir yere yazilmamis
 * olur. Once YAZILIR, sonra gonderilir; gonderim sonucu ayni satira dusulur.
 *
 * ## Ne saklanmiyor
 *
 * IP adresi, tarayici bilgisi, referans adresi SAKLANMAZ (plan 1.2, 1.3:
 * davranis verisi toplanmaz, profil olusturulmaz). Hiz siniri icin IP yalnizca
 * BELLEKTE ve gecici tutulur, diske yazilmaz.
 *
 * ## Saklama suresi
 *
 * Mesajlar 90 gun saklanir, sonra silinir (gizlilik sayfasi bunu taahhut eder).
 * `purgeOld` modul yuklenirken, her `saveMessage` oncesinde ve gunde bir kez
 * (unref'li setInterval) calisir; cron yoktur.
 */

/** Mesaj saklama suresi (gun). */
export const SAKLAMA_GUN = 90;

export type MessageKind = "oneri" | "duzeltme" | "iletisim";

export interface NewMessage {
  kind: MessageKind;
  /** "2:255" ya da null */
  verseRef: string | null;
  name: string | null;
  email: string | null;
  body: string;
}

const db = (() => {
  mkdirSync(dirname(config.dbPath), { recursive: true });
  const database = new Database(config.dbPath);
  database.pragma("journal_mode = WAL");
  database.exec(`
    CREATE TABLE IF NOT EXISTS message (
      id          INTEGER PRIMARY KEY AUTOINCREMENT,
      created_at  TEXT    NOT NULL,
      kind        TEXT    NOT NULL CHECK (kind IN ('oneri','duzeltme','iletisim')),
      verse_ref   TEXT,
      name        TEXT,
      email       TEXT,
      body        TEXT    NOT NULL CHECK (length(trim(body)) > 0),
      mail_sent   INTEGER NOT NULL DEFAULT 0,
      mail_error  TEXT
    );
    CREATE INDEX IF NOT EXISTS message_created_idx ON message (created_at);
    CREATE INDEX IF NOT EXISTS message_unsent_idx  ON message (mail_sent) WHERE mail_sent = 0;
  `);
  /*
   * Yeniden deneme sutunlari (2026-12). Tablo canlida zaten var; CREATE TABLE
   * IF NOT EXISTS onu degistirmez, bu yuzden eksik sutun burada eklenir.
   * Eski satirlar `attempts = 0` ile baslar: dusmus olanlar ilk turda denenir.
   */
  const columns = new Set(
    (database.pragma("table_info(message)") as { name: string }[]).map((column) => column.name),
  );
  if (!columns.has("attempts")) {
    database.exec("ALTER TABLE message ADD COLUMN attempts INTEGER NOT NULL DEFAULT 0");
  }
  if (!columns.has("last_attempt_at")) {
    database.exec("ALTER TABLE message ADD COLUMN last_attempt_at TEXT");
  }
  return database;
})();

const insert = db.prepare(`
  INSERT INTO message (created_at, kind, verse_ref, name, email, body)
  VALUES (@createdAt, @kind, @verseRef, @name, @email, @body)
`);

const deleteOld = db.prepare("DELETE FROM message WHERE created_at < ?");

const markSent = db.prepare(`
  UPDATE message SET mail_sent = 1, mail_error = NULL,
         attempts = attempts + 1, last_attempt_at = @at
   WHERE id = @id
`);
const markFailed = db.prepare(`
  UPDATE message SET mail_sent = 0, mail_error = @error,
         attempts = attempts + 1, last_attempt_at = @at
   WHERE id = @id
`);

/** SAKLAMA_GUN'den eski mesajlari siler; silinen satir sayisini dondurur. */
export function purgeOld(now: Date = new Date()): number {
  const cutoff = new Date(now.getTime() - SAKLAMA_GUN * 24 * 60 * 60 * 1000).toISOString();
  return Number(deleteOld.run(cutoff).changes);
}

purgeOld();

// Hizmet uzun sure mesaj almadan calissa da silme gerceklesir; unref ile surec kapanmayi engellemez.
setInterval(
  () => {
    try {
      purgeOld();
    } catch (err) {
      console.error("purgeOld basarisiz:", err);
    }
  },
  24 * 60 * 60 * 1000,
).unref();

export function saveMessage(message: NewMessage): number {
  purgeOld();
  const result = insert.run({ ...message, createdAt: new Date().toISOString() });
  return Number(result.lastInsertRowid);
}

export function recordMailResult(id: number, error: string | null): void {
  const at = new Date().toISOString();
  if (error === null) markSent.run({ id, at });
  else markFailed.run({ id, at, error: error.slice(0, 500) });
}

export interface UnsentMessage extends RetryState {
  id: number;
  message: NewMessage;
}

interface UnsentRow {
  id: number;
  created_at: string;
  kind: MessageKind;
  verse_ref: string | null;
  name: string | null;
  email: string | null;
  body: string;
  attempts: number;
  last_attempt_at: string | null;
}

const selectUnsent = db.prepare(`
  SELECT id, created_at, kind, verse_ref, name, email, body, attempts, last_attempt_at
    FROM message
   WHERE mail_sent = 0 AND attempts < ?
   ORDER BY id
`);

/** Hâlâ denenebilecek mesajlar; vadesinin gelip gelmedigine retry.ts karar verir. */
export function unsentMessages(): UnsentMessage[] {
  return (selectUnsent.all(MAX_ATTEMPTS) as UnsentRow[]).map((row) => ({
    id: row.id,
    attempts: row.attempts,
    lastAttemptAt: row.last_attempt_at,
    createdAt: row.created_at,
    message: {
      kind: row.kind,
      verseRef: row.verse_ref,
      name: row.name,
      email: row.email,
      body: row.body,
    },
  }));
}

/** Deneme hakki biten mesaj sayisi — artik kendiliginden gitmeyecek, elle okunmali. */
export function abandonedCount(): number {
  const row = db
    .prepare("SELECT count(*) AS n FROM message WHERE mail_sent = 0 AND attempts >= ?")
    .get(MAX_ATTEMPTS) as { n: number };
  return row.n;
}

/** Gonderilememis mesaj sayisi — saglik ucunda gorunur. */
export function unsentCount(): number {
  const row = db.prepare("SELECT count(*) AS n FROM message WHERE mail_sent = 0").get() as {
    n: number;
  };
  return row.n;
}
