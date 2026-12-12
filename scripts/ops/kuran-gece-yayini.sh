#!/usr/bin/env bash
#
# kurankesfi.tr — gece yayini.
#
# NEDEN VAR: ana sayfadaki "Kur'an'da bugun" blogu BUILD gunune gore secilir
# (site statik; bkz. apps/web/src/components/landing/Bugun.astro). Yayin
# alinmayan gunlerde blok eski tarihte kaliyordu. Bu betik her gece siteyi
# yeniden derleyip yayinlar (kuran-gece-yayini.timer, 00:05).
#
# NE YAPAR:  pnpm build:web  →  pnpm run deploy  (verify, baglanti denetimi,
# atomik yayin, duman testi, basarisizsa kendiliginden geri donus).
# Veri (build:data) YENIDEN URETILMEZ; o adim elle ve bilerek atilir.
#
# NE ZAMAN YAYINLAMAZ — sessizce yanlis seyi yayinlamamak icin:
#   - depo `main` dalinda degilse           (yarim bir is dalda duruyor olabilir)
#   - calisma agacinda degisiklik varsa     (commit edilmemis is yayina cikmasin)
#   - baska bir build ya da yayin suruyorsa
# Bu durumlarda 1 ile cikar; blok eski tarihte kalir ve kuran-izleme "bugun"
# denetimi uyarir.
#
# Gunluk: journalctl -u kuran-gece-yayini

set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
cd "$REPO_ROOT"

log() { printf '%s\n' "$*"; }
skip() { log "YAYINLANMADI  $*"; exit 1; }

exec 8>/run/lock/kuran-gece-yayini.lock
flock -n 8 || skip "baska bir gece yayini suruyor"

branch="$(git rev-parse --abbrev-ref HEAD)"
[ "$branch" = "main" ] || skip "depo '$branch' dalinda, main degil"
[ -z "$(git status --porcelain)" ] || skip "calisma agacinda commit edilmemis degisiklik var"

# Ayni anda iki astro build'i dist'i bozar (docs/DURUM.md tuzaklar).
if ps -eo comm,args --no-headers | awk '$1 == "node" && /astro\.mjs build/ { found = 1 } END { exit !found }'; then
  skip "baska bir build suruyor"
fi

log "gece yayini: $(git rev-parse --short HEAD)"
pnpm build:web
pnpm run deploy
log "gece yayini tamam"
