/**
 * Ana sayfa bölümlerinin ORTAK verisi.
 *
 * Bölümler `components/landing/` altında ayrı bileşenlerdir; birden fazlasının
 * kullandığı değerler burada bir kez hesaplanır ki aynı sayı sayfanın iki
 * yerinde iki ayrı yoldan üretilmesin (bkz. 2026-09-07: "26 meal" / "54 meal").
 */

import { getAuthorsIndex, getDefaultAuthor, getSurahsIndex, getVerseDetail } from "~/lib/data";

export const { surahs, totals } = getSurahsIndex();
const authors = getAuthorsIndex().authors;
export const turkishAuthors = authors.filter((a) => a.language === "tr");
export const englishAuthors = authors.filter((a) => a.language === "en");
export const defaultAuthor = getDefaultAuthor();

/**
 * Hero ayeti: Âl-i İmrân 103. Sabit seçim — sayfanın "ağ" fikrini taşıyan
 * ayet bu ("Allah'ın ipine hep birlikte sarılın"). Metin ve meal yine
 * veriden gelir, koda gömülmez.
 */
export const heroVerse = getVerseDetail(3, 103);
export const heroTranslation = heroVerse.translations.find((t) => t.authorSlug === defaultAuthor.slug);

/** Hero ayetinin kendi sayfası; birkaç bölüm "hazır örnek" olarak buraya bağlanır. */
export const heroVerseHref = `/${heroVerse.surahSlug}/${String(heroVerse.verseNumber)}`;
