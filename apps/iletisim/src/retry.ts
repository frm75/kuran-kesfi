/**
 * Gonderilemeyen postanin yeniden denenmesi — zamanlama kurallari.
 *
 * ## Neden var
 *
 * Mesaj once veritabanina yazilir, sonra postalanir (bkz. store.ts). Posta
 * dusunce satir `mail_sent = 0` kalir ve mesaj kaybolmaz — ama 2026-12'ye
 * kadar kimse onu yeniden denemiyordu: SMTP bes dakika kapali kalsa o
 * araliktaki mesajlar, biri veritabanina elle bakana kadar okunmuyordu.
 *
 * ## Kurallar
 *
 * - Aralik her denemede uzar (5 dk → 24 saat). Kalici bir hata (yanlis sifre,
 *   dogrulanmamis gonderen) dakikada bir denenip Brevo kotasini yemesin.
 * - `MAX_ATTEMPTS` denemeden sonra BIRAKILIR (~4 gun). Satir silinmez;
 *   saglik ucunda `vazgecilen` olarak gorunur ve elle okunur.
 * - Hic denenmemis satir (`attempts = 0`) da ele alinir: surec, kayit ile
 *   gonderim arasinda olduyse ilk deneme hic yapilmamistir. Ilk denemesi
 *   hâlâ suren taze satirla karismasin diye `FIRST_ATTEMPT_GRACE_MS` beklenir.
 *
 * Bu dosya saf islevlerdir (saat disaridan verilir); dongu server.ts'te.
 */

export const MAX_ATTEMPTS = 10;

/** Ilk gonderimin bitmesi icin taninan sure; SMTP zaman asimlarindan uzun. */
export const FIRST_ATTEMPT_GRACE_MS = 2 * 60_000;

const MINUTE = 60_000;
/** n. basarisiz denemeden sonra beklenecek sure. Liste bitince son deger surer. */
const DELAYS_MS = [5, 15, 60, 180, 360, 720, 1440].map((minutes) => minutes * MINUTE);

/** @param attempts o ana kadar yapilmis (basarisiz) deneme sayisi, >= 1 */
export function retryDelayMs(attempts: number): number {
  const index = Math.min(Math.max(attempts, 1), DELAYS_MS.length) - 1;
  // Dizin yukarida sinirlandi; `?? 0` yalnizca tip denetimi icin.
  return DELAYS_MS[index] ?? 0;
}

export interface RetryState {
  attempts: number;
  /** ISO zaman; hic denenmediyse null */
  lastAttemptAt: string | null;
  /** ISO zaman */
  createdAt: string;
}

export function isRetryDue(state: RetryState, now: number): boolean {
  if (state.attempts >= MAX_ATTEMPTS) return false;
  if (state.attempts === 0 || state.lastAttemptAt === null) {
    return now - Date.parse(state.createdAt) >= FIRST_ATTEMPT_GRACE_MS;
  }
  return now - Date.parse(state.lastAttemptAt) >= retryDelayMs(state.attempts);
}
