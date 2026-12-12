#!/usr/bin/env bash
#
# kurankesfi.tr — yedegin sunucu disi kopyasi (Cloudflare R2, OZEL kova).
#
# NEDEN VAR: gecelik yedek (kuran-backup.sh) ayni diskte durur; disk ya da
# sunucu giderse yedek de gider. Bu betik son yedegi SIFRELEYIP ayri bir
# kovaya yukler. kuran-backup.sh sonunda cagirir.
#
# NEDEN SIFRELI: yedekte .env (butun sirlar), iletisim mesajlari ve bot
# aboneleri var. Kova ozel olsa da icerik saglayiciya acik metin verilmez.
# Sifreleme gpg simetrik AES-256; parola /etc/kuran/yedek.env icinde.
#
#   !! PAROLANIN BIR KOPYASI SUNUCU DISINDA DURMALI (parola yoneticisi). !!
#   Sunucu giderse parola da gider ve kovadaki yedekler ACILAMAZ.
#
# NEDEN MEDYA KOVASI DEGIL: kuran-medya herkese acik sunuluyor
# (medya.kurankesfi.tr). Yedek, sifreli bile olsa, oraya konmaz; ayri kova
# ve yalnizca o kovaya yetkili ayri bir anahtar gerekir.
#
# YAPILANDIRMA — /etc/kuran/yedek.env (600 root):
#   YEDEK_PASSPHRASE          sifreleme parolasi (kurulumda uretilir)
#   YEDEK_R2_ACCOUNT_ID       Cloudflare hesap kimligi
#   YEDEK_R2_BUCKET           ozel kova adi (or. kuran-yedek)
#   YEDEK_R2_ACCESS_KEY_ID    yalnizca o kovaya Object Read & Write
#   YEDEK_R2_SECRET_ACCESS_KEY
# R2 anahtarlari bossa betik HATA VERMEZ: "yapilandirilmamis" der, 0 ile cikar.
#
# Kovada ne olur:
#   gunluk/<zaman>.tar.gpg          o gecenin yedek dizini (sqlite, postgres, env)
#   cache/cache-<iz>.tar.gz.gpg     cache arsivi; kovada yoksa yuklenir
# Eski nesneleri bu betik SILMEZ: kovaya yasam dongusu kurali konur
# (gunluk/ 30 gun). Anahtarin silme yetkisine ihtiyaci olmaz.
#
# Kullanim:
#   scripts/ops/kuran-offsite.sh                 son yedegi yukle
#   scripts/ops/kuran-offsite.sh --indir <nesne> <hedef>   indir ve sifreyi ac
# Geri yukleme: docs/YEDEK.md

set -euo pipefail
umask 077

CONF="${KURAN_OFFSITE_CONF:-/etc/kuran/yedek.env}"
DEST="${KURAN_BACKUP_DIR:-/opt/kuran-yedek}"
MARKER="$DEST/.offsite-last"

log() { printf '%s  %s\n' "$(date -u +%Y-%m-%dT%H:%M:%SZ)" "$*"; }
die() { log "HATA  $*" >&2; exit 1; }

[ -r "$CONF" ] || { log "sunucu disi kopya yapilandirilmamis ($CONF yok)"; exit 0; }
set -a
# shellcheck disable=SC1090
. "$CONF"
set +a

if [ -z "${YEDEK_R2_ACCOUNT_ID:-}" ] || [ -z "${YEDEK_R2_BUCKET:-}" ] ||
   [ -z "${YEDEK_R2_ACCESS_KEY_ID:-}" ] || [ -z "${YEDEK_R2_SECRET_ACCESS_KEY:-}" ]; then
  log "sunucu disi kopya yapilandirilmamis (YEDEK_R2_* bos)"
  exit 0
fi
[ -n "${YEDEK_PASSPHRASE:-}" ] || die "YEDEK_PASSPHRASE bos; sifresiz yukleme yapilmaz"

BASE="${YEDEK_R2_ENDPOINT:-https://$YEDEK_R2_ACCOUNT_ID.r2.cloudflarestorage.com}/$YEDEK_R2_BUCKET"
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT

# Imzali istek. Kimlik bilgisi komut satirina YAZILMAZ (ps'te gorunurdu);
# curl onu stdin'den okudugu yapilandirmadan alir.
#   $1 yontem, $2 nesne anahtari, $3 govde ozeti (sha256), geri kalan curl argumanlari
#
# R2 `x-amz-content-sha256` basligini ZORUNLU tutar; curl 7.81 imzayi govde
# ozetiyle hesaplar ama basligi kendisi gondermez. Baslik elle eklenir ve
# curl'un hesapladigi ozetle AYNI olmak zorundadir (govdesiz istekte bos
# dizgenin ozeti).
EMPTY_SHA256="e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855"
s3() {
  local method="$1" key="$2" digest="$3"; shift 3
  printf 'user = "%s:%s"\n' "$YEDEK_R2_ACCESS_KEY_ID" "$YEDEK_R2_SECRET_ACCESS_KEY" |
    curl -sS -K - --aws-sigv4 "aws:amz:auto:s3" -X "$method" \
      -H "x-amz-content-sha256: $digest" \
      --max-time 900 -o "$work/response" -w '%{http_code}' "$@" "$BASE/$key"
}

encrypt() {  # $1 kaynak dosya, $2 hedef
  gpg --batch --quiet --yes --symmetric --cipher-algo AES256 --compress-algo none \
    --pinentry-mode loopback --passphrase-fd 3 -o "$2" "$1" 3<<<"$YEDEK_PASSPHRASE"
}

decrypt() {  # $1 kaynak, $2 hedef
  gpg --batch --quiet --yes --decrypt \
    --pinentry-mode loopback --passphrase-fd 3 -o "$2" "$1" 3<<<"$YEDEK_PASSPHRASE"
}

# curl 7.81 imzayi yalnizca --data-binary govdesi icin dogru hesaplar
# (-T ile yuklenen dosyanin ozeti imzaya girmez, R2 reddeder). Dosya bu
# yuzden bellege okunur; en buyuk nesne ~65 MB.
put() {  # $1 yerel dosya, $2 nesne anahtari
  local code
  code="$(s3 PUT "$2" "$(sha256sum "$1" | cut -d' ' -f1)" \
    -H 'Content-Type: application/octet-stream' --data-binary "@$1")" || code="000"
  [ "$code" = "200" ] || die "yukleme basarisiz: $2 (HTTP $code) $(head -c 200 "$work/response" 2>/dev/null)"
}

exists() {  # $1 nesne anahtari
  local code
  code="$(s3 HEAD "$1" "$EMPTY_SHA256" -I)" || code="000"
  case "$code" in
    200) return 0 ;;
    404) return 1 ;;
    *) die "kova okunamadi: $1 (HTTP $code)" ;;
  esac
}

if [ "${1:-}" = "--indir" ]; then
  [ "$#" -eq 3 ] || die "kullanim: --indir <nesne anahtari> <hedef dosya>"
  # Govde s3()'un yazdigi "$work/response" dosyasina iner.
  code="$(s3 GET "$2" "$EMPTY_SHA256")" || code="000"
  [ "$code" = "200" ] || die "indirme basarisiz: $2 (HTTP $code)"
  decrypt "$work/response" "$3"
  log "indirildi ve acildi: $3"
  exit 0
fi

newest="$(find "$DEST" -mindepth 1 -maxdepth 1 -type d -name '20*Z' | sort | tail -n 1)"
[ -n "$newest" ] || die "$DEST altinda yedek yok"
stamp="$(basename "$newest")"

tar -C "$DEST" -cf "$work/$stamp.tar" "$stamp"
encrypt "$work/$stamp.tar" "$work/$stamp.tar.gpg"
rm -f "$work/$stamp.tar"
put "$work/$stamp.tar.gpg" "gunluk/$stamp.tar.gpg"
log "yuklendi  gunluk/$stamp.tar.gpg ($(du -h "$work/$stamp.tar.gpg" | cut -f1))"
rm -f "$work/$stamp.tar.gpg"

if [ -f "$newest/cache.sig" ]; then
  sig="$(cat "$newest/cache.sig")"
  cache_tar="$DEST/cache/cache-$sig.tar.gz"
  key="cache/cache-$sig.tar.gz.gpg"
  if [ -f "$cache_tar" ]; then
    if exists "$key"; then
      log "cache  kovada var"
    else
      encrypt "$cache_tar" "$work/cache.gpg"
      put "$work/cache.gpg" "$key"
      log "yuklendi  $key ($(du -h "$work/cache.gpg" | cut -f1))"
    fi
  fi
fi

# kuran-izleme bu dosyanin yasina bakar.
printf '%s\n' "$stamp" >"$MARKER"
log "sunucu disi kopya tamam"
