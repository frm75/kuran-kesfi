#!/usr/bin/env bash
#
# Sema sapma denetimi — canli veritabani, depodaki DDL ile ayni mi?
#
# Canli sema iki dosyadan kurulur (bkz. infra/db/docker-compose.yml):
#   infra/db/schema.sql                              cekirdek, elle yazilir
#   packages/schema/migrations/postgres/001_init.sql hoca notu, Zod'dan uretilir
#
# Goc calistiricisi yok: canliya degisiklik elle ALTER ile uygulanir. Biri
# unutulursa hicbir sey hata vermez. 2026-12-12'de boyle bir sapma bulundu:
# scholar_note.note_type kisiti uc aydir eski degeri tasiyordu.
#
# Bu betik ayni kapsayicida gecici bir veritabani kurar, iki dosyayi uygular
# ve katalogdan cikarilan kanonik tanimi canliyla karsilastirir.
#
# BILEREK YOK SAYILANLAR:
#   - kolon sirasi ve enum etiket sirasi (ALTER ile eklenen sona duser;
#     hicbir sorgu sirali enum karsilastirmasi yapmaz)
#   - import_state tablosu: semada degil, kodda kurulur
#     (packages/pipeline/src/fingerprint.ts, IMPORT_STATE_DDL)
#
# Calistirma:  pnpm lint:schema
# Cikis kodu:  0 ayni, 1 sapma var, 2 denetim calisamadi
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
PG_CONTAINER="${PG_CONTAINER:-kuran-pg}"
SCRATCH_DB="kuran_schema_check"

die() { printf 'HATA  %s\n' "$*" >&2; exit 2; }

docker ps --format '{{.Names}}' | grep -x "$PG_CONTAINER" >/dev/null \
  || die "$PG_CONTAINER kapsayicisi calismiyor"

psql_in() {
  # $1 veritabani ("@" = POSTGRES_DB), geri kalan psql argumanlari; stdin SQL.
  local db="$1"; shift
  docker exec -i -e SC_DB="$db" "$PG_CONTAINER" sh -c \
    'db="$SC_DB"; [ "$db" = "@" ] && db="$POSTGRES_DB"; exec psql -U "$POSTGRES_USER" -d "$db" -q -v ON_ERROR_STOP=1 "$@"' \
    sh "$@"
}

work="$(mktemp -d)"
cleanup() {
  echo "DROP DATABASE IF EXISTS $SCRATCH_DB;" | psql_in postgres >/dev/null 2>&1 || true
  rm -rf "$work"
}
trap cleanup EXIT

# Katalogdan kanonik tanim: her nesne tek satir, sirali.
read -r -d '' DESCRIBE <<'SQL' || true
SELECT line FROM (
  SELECT 'kolon|' || table_name || '.' || column_name || '|' || udt_name
         || '|' || COALESCE(character_maximum_length::text, '')
         || '|' || is_nullable || '|' || COALESCE(column_default, '')
         || '|' || is_identity || '|' || COALESCE(identity_generation, '') AS line
    FROM information_schema.columns WHERE table_schema = 'public'
  UNION ALL
  SELECT 'kisit|' || CASE WHEN conrelid = 0 THEN '-' ELSE conrelid::regclass::text END
         || '|' || conname || '|' || pg_get_constraintdef(oid)
    FROM pg_constraint WHERE connamespace = 'public'::regnamespace
  UNION ALL
  SELECT 'dizin|' || indexdef FROM pg_indexes WHERE schemaname = 'public'
  UNION ALL
  SELECT 'enum|' || t.typname || '|' || string_agg(e.enumlabel, ',' ORDER BY e.enumlabel)
    FROM pg_type t JOIN pg_enum e ON e.enumtypid = t.oid
   WHERE t.typnamespace = 'public'::regnamespace GROUP BY t.typname
  UNION ALL
  SELECT 'islev|' || p.oid::regprocedure::text || '|' || md5(pg_get_functiondef(p.oid))
    FROM pg_proc p WHERE p.pronamespace = 'public'::regnamespace AND p.prokind = 'f'
  UNION ALL
  SELECT 'tetik|' || tgrelid::regclass::text || '|' || pg_get_triggerdef(oid)
    FROM pg_trigger WHERE NOT tgisinternal
  UNION ALL
  SELECT 'gorunum|' || viewname || '|' || md5(definition)
    FROM pg_views WHERE schemaname = 'public'
  UNION ALL
  SELECT 'aciklama|' || c.relname || '|' || COALESCE(a.attname, '') || '|' || md5(d.description)
    FROM pg_description d
    JOIN pg_class c ON c.oid = d.objoid AND d.classoid = 'pg_class'::regclass
    LEFT JOIN pg_attribute a ON a.attrelid = c.oid AND a.attnum = d.objsubid AND d.objsubid > 0
   WHERE c.relnamespace = 'public'::regnamespace
) s ORDER BY line COLLATE "C";
SQL

describe() {
  # import_state bilerek semada degil; bkz. dosya basi.
  printf '%s\n' "$DESCRIBE" | psql_in "$1" -At \
    | grep -v -E '^[a-z]+\|(public\.)?import_state([.|]|$)' \
    | grep -v -E '^dizin\|.* ON public\.import_state ' || true
}

{
  echo "DROP DATABASE IF EXISTS $SCRATCH_DB;"
  echo "CREATE DATABASE $SCRATCH_DB;"
} | psql_in postgres 2>"$work/err" || die "gecici veritabani kurulamadi: $(cat "$work/err")"

for ddl in infra/db/schema.sql packages/schema/migrations/postgres/001_init.sql; do
  psql_in "$SCRATCH_DB" <"$ROOT/$ddl" >/dev/null 2>"$work/err" \
    || die "$ddl bos veritabanina uygulanamadi: $(grep -v NOTICE "$work/err" | head -3)"
done

describe "$SCRATCH_DB" >"$work/repo.txt"
describe "@" >"$work/live.txt"
[ -s "$work/repo.txt" ] && [ -s "$work/live.txt" ] || die "katalog sorgusu bos dondu"

if diff "$work/repo.txt" "$work/live.txt" >"$work/diff.txt"; then
  printf 'sema denetimi temiz: %s nesne, canli = depo\n' "$(wc -l <"$work/repo.txt")"
  exit 0
fi

echo "SEMA SAPMASI — '<' depodaki DDL, '>' canli veritabani:"
grep -E '^[<>]' "$work/diff.txt"
echo
echo "Canli eksikse ALTER ile uygula; depo eksikse DDL'i guncelle."
exit 1
