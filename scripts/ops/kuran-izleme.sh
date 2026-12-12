#!/usr/bin/env bash
#
# kurankesfi.tr — izleme ve uyari.
#
# Bes dakikada bir calisir (kuran-izleme.timer). Bir sey bozulunca ve
# duzelince BIR KEZ Telegram bildirimi atar; her turda tekrar etmez.
#
# NEDEN VAR: 2026-12'ye kadar site, form arka ucu, bot ya da gecelik yedek
# dusse kimse haber almiyordu. Servisler kendini yeniden baslatir ama
# "yeniden baslayip yine olen" ya da "sessizce duran yedek" gorunmezdi.
#
# KURALLAR
#   - Bir denetim art arda FAIL_THRESHOLD kez dusmeden uyari atilmaz
#     (tek seferlik ag hicikirigi icin gece bildirim gitmesin).
#   - Bozuk kaldigi surece REMIND_HOURS saatte bir hatirlatilir.
#   - Bildirim GONDERILEMEZSE durum dosyalari yazilmaz: sonraki tur ayni
#     gecisi yeniden hesaplar ve yeniden dener. Uyari sessizce kaybolmaz.
#   - Sohbet kimligi tanimli degilse yalnizca gunluge yazar (journalctl).
#
# YAPILANDIRMA (/etc/kuran/izleme.env, 600 root — bkz. infra/systemd/README.md)
#   IZLEME_TELEGRAM_CHAT_ID   bildirimin gidecegi sohbet; bossa yalniz gunluk
#   BOT_TOKEN                 /etc/kuran/bot.env'den gelir (ayni bot)
#
# Kullanim:
#   scripts/ops/kuran-izleme.sh            bir tur
#   scripts/ops/kuran-izleme.sh --durum    yalniz denetle ve yaz; durum/bildirim yok
#   scripts/ops/kuran-izleme.sh --deneme   deneme bildirimi gonder
#
# Cikis kodu: 0 tur tamamlandi (denetim dusmus olsa bile), 1 bildirim gonderilemedi.

set -uo pipefail
umask 077

STATE_DIR="${IZLEME_STATE_DIR:-/var/lib/kuran-izleme}"
SITE_URL="${IZLEME_SITE_URL:-https://kurankesfi.tr}"
FORM_URL="${IZLEME_FORM_URL:-http://127.0.0.1:4380/api/iletisim/durum}"
BOT_URL="${IZLEME_BOT_URL:-http://127.0.0.1:4330/api/bot/durum}"
BACKUP_DIR="${KURAN_BACKUP_DIR:-/opt/kuran-yedek}"
TELEGRAM_API="${IZLEME_TELEGRAM_API:-https://api.telegram.org}"
CHAT_ID="${IZLEME_TELEGRAM_CHAT_ID:-}"
TOKEN="${BOT_TOKEN:-}"

FAIL_THRESHOLD=2
REMIND_HOURS=24
BACKUP_MAX_AGE_HOURS=26   # yedek gecelik; 26 saat bir gecikmeyi tolere eder
DISK_MAX_PERCENT=90
TLS_MIN_DAYS=14

mode="${1:-}"
now="$(date +%s)"
log() { printf '%s\n' "$*"; }

# --- bildirim ----------------------------------------------------------------
# Donus: 0 gonderildi ya da kanal yok (gunluge yazildi), 1 gonderilemedi.
notify() {
  local text="$1"
  if [ -z "$CHAT_ID" ] || [ -z "$TOKEN" ]; then
    log "BILDIRIM (kanal tanimli degil, yalniz gunluk):"
    log "$text"
    return 0
  fi
  local code
  # Belirtec adresin parcasi; hata ciktisi gunluge YAZILMAZ (-s, stderr atilir).
  # --retry YOK: curl yeniden denerken -o /dev/null'u kesemeyip 23 ile cikiyor
  # ve gercek HTTP kodu kayboluyor. Yeniden deneme zaten sonraki turda yapilir.
  code="$(curl -s -o /dev/null -w '%{http_code}' --max-time 20 \
    --data-urlencode "chat_id=$CHAT_ID" \
    --data-urlencode "text=$text" \
    --data-urlencode "disable_web_page_preview=true" \
    "$TELEGRAM_API/bot$TOKEN/sendMessage" 2>/dev/null)" || code="000"
  if [ "$code" = "200" ]; then
    log "bildirim gonderildi"
    return 0
  fi
  log "BILDIRIM GONDERILEMEDI (HTTP $code); sonraki turda yeniden denenecek"
  return 1
}

if [ "$mode" = "--deneme" ]; then
  notify "kurankesfi.tr izleme: deneme bildirimi. Bu mesaji goruyorsan uyari kanali calisiyor."
  exit $?
fi

# --- denetimler --------------------------------------------------------------
# Her denetim tek satir yazar: "<ad>|ok|<ozet>" ya da "<ad>|fail|<ozet>".
results=()
ok()   { results+=("$1|ok|$2"); }
fail() { results+=("$1|fail|$2"); }

check_site() {
  local code
  code="$(curl -s -o /dev/null -w '%{http_code}' --max-time 20 "$SITE_URL/" 2>/dev/null)" || code="000"
  if [ "$code" = "200" ]; then ok site "ana sayfa 200"; else fail site "ana sayfa HTTP $code"; fi
}

# Ana sayfadaki "Kur'an'da bugun" blogu build gunune gore secilir; gece yayini
# (kuran-gece-yayini.timer, 00:05) calismazsa eski tarihte kalir ve kimse
# hata almaz. Saat 01:00'e kadar denetlenmez: yayin o sirada suruyor olabilir.
check_today() {
  local months=(Ocak Şubat Mart Nisan Mayıs Haziran Temmuz Ağustos Eylül Ekim Kasım Aralık)
  local today page
  if [ "$(date +%-H)" -lt 1 ]; then
    ok bugun "gece yayini penceresi; denetlenmedi"
    return
  fi
  today="$(date +%-d) ${months[$(( $(date +%-m) - 1 ))]} $(date +%Y)"
  page="$(curl -s --max-time 20 "$SITE_URL/" 2>/dev/null)" || page=""
  if grep -F -- "$today —" <<<"$page" >/dev/null; then
    ok bugun "\"Kur'an'da bugun\" guncel ($today)"
  else
    fail bugun "\"Kur'an'da bugun\" blogu bugunun tarihini ($today) tasimiyor; gece yayini calismamis olabilir (journalctl -u kuran-gece-yayini)"
  fi
}

check_form() {
  local body
  body="$(curl -s --max-time 10 "$FORM_URL" 2>/dev/null)" || body=""
  if [ "$(jq -r '.ok // false' <<<"$body" 2>/dev/null)" != "true" ]; then
    fail form "iletisim arka ucu yanit vermiyor"
    return
  fi
  ok form "iletisim arka ucu ayakta"
  if [ "$(jq -r '.smtp // false' <<<"$body")" = "true" ]; then
    ok form-smtp "SMTP yapilandirilmis"
  else
    fail form-smtp "SMTP yapilandirilmamis; mesajlar yalniz veritabanina yaziliyor"
  fi
  local abandoned
  abandoned="$(jq -r '.vazgecilen // 0' <<<"$body")"
  if [ "$abandoned" = "0" ]; then
    ok form-posta "birakilan posta yok"
  else
    fail form-posta "$abandoned mesajin postasi gonderilemedi ve birakildi; veritabanindan elle okunmali"
  fi
}

check_bot() {
  local body
  body="$(curl -s --max-time 10 "$BOT_URL" 2>/dev/null)" || body=""
  if [ "$(jq -r '.ok // false' <<<"$body" 2>/dev/null)" = "true" ]; then
    ok bot "Telegram botu ayakta"
  else
    fail bot "Telegram botu yanit vermiyor (kuran-bot: $(systemctl is-active kuran-bot 2>/dev/null || true))"
  fi
}

check_nginx() {
  if systemctl is-active --quiet nginx; then ok nginx "nginx calisiyor"; else fail nginx "nginx calismiyor"; fi
}

check_pg() {
  # Yalnizca build veritabani: dusmesi siteyi ETKILEMEZ, ama sonraki build'i durdurur.
  if [ "$(docker inspect -f '{{.State.Running}}' kuran-pg 2>/dev/null)" = "true" ]; then
    ok pg "kuran-pg calisiyor"
  else
    fail pg "kuran-pg kapsayicisi calismiyor (site etkilenmez; build alinamaz)"
  fi
}

check_backup() {
  local newest age
  newest="$(find "$BACKUP_DIR" -mindepth 1 -maxdepth 1 -type d -name '20*Z' 2>/dev/null | sort | tail -n 1)"
  if [ -z "$newest" ]; then
    fail yedek "$BACKUP_DIR altinda yedek yok"
    return
  fi
  age=$(( (now - $(stat -c %Y "$newest")) / 3600 ))
  if [ "$age" -le "$BACKUP_MAX_AGE_HOURS" ]; then
    ok yedek "son yedek $age saat once ($(basename "$newest"))"
  else
    fail yedek "son yedek $age saat once ($(basename "$newest")); gecelik yedek calismiyor olabilir"
  fi
}

# Sunucu disi kopya (kuran-offsite.sh). Yapilandirilmamissa uyari ATILMAZ:
# o bilinen bir eksik, ariza degil; --durum ciktisinda gorunur.
check_offsite() {
  local conf="${KURAN_OFFSITE_CONF:-/etc/kuran/yedek.env}" marker="$BACKUP_DIR/.offsite-last" age
  if ! grep -E '^YEDEK_R2_BUCKET=.+' "$conf" >/dev/null 2>&1; then
    ok yedek-dis "sunucu disi kopya YAPILANDIRILMAMIS (yedek yalniz bu diskte)"
    return
  fi
  if [ ! -f "$marker" ]; then
    fail yedek-dis "sunucu disi kopya hic yuklenmemis (/var/log/kuran-backup.log)"
    return
  fi
  age=$(( (now - $(stat -c %Y "$marker")) / 3600 ))
  if [ "$age" -le "$BACKUP_MAX_AGE_HOURS" ]; then
    ok yedek-dis "sunucu disi kopya $age saat once ($(cat "$marker"))"
  else
    fail yedek-dis "sunucu disi kopya $age saat once; yukleme calismiyor (/var/log/kuran-backup.log)"
  fi
}

check_disk() {
  local line used mount worst="" worst_used=0
  while read -r used mount; do
    used="${used%\%}"
    if [ "$used" -gt "$worst_used" ]; then worst_used="$used"; worst="$mount"; fi
  done < <(df -P / /opt /www 2>/dev/null | awk 'NR > 1 { print $5, $6 }' | sort -u)
  if [ "$worst_used" -lt "$DISK_MAX_PERCENT" ]; then
    ok disk "disk %$worst_used dolu ($worst)"
  else
    fail disk "disk %$worst_used dolu ($worst); yayin ve yedek yer bulamayabilir"
  fi
}

check_tls() {
  local host end days
  host="${SITE_URL#https://}"; host="${host%%/*}"
  end="$(echo | timeout 15 openssl s_client -servername "$host" -connect "$host:443" 2>/dev/null \
    | openssl x509 -noout -enddate 2>/dev/null)" || end=""
  end="${end#notAfter=}"
  if [ -z "$end" ]; then
    fail tls "sertifika okunamadi"
    return
  fi
  days=$(( ($(date -d "$end" +%s) - now) / 86400 ))
  if [ "$days" -ge "$TLS_MIN_DAYS" ]; then
    ok tls "sertifika $days gun gecerli"
  else
    fail tls "sertifika $days gun sonra bitiyor; yenileme calismiyor olabilir"
  fi
}

check_site
check_today
check_form
check_bot
check_nginx
check_pg
check_backup
check_offsite
check_disk
check_tls

if [ "$mode" = "--durum" ]; then
  for line in "${results[@]}"; do
    IFS='|' read -r name status summary <<<"$line"
    printf '%-5s %-11s %s\n' "$status" "$name" "$summary"
  done
  exit 0
fi

# --- durum gecisleri ---------------------------------------------------------
# Durum dosyasi: "<ardisik dusus>|<uyari atildi mi 0/1>|<son bildirim epoch>"
mkdir -p "$STATE_DIR"
exec 9>"$STATE_DIR/.lock"
flock -n 9 || { log "baska bir izleme turu suruyor"; exit 0; }

pending="$(mktemp -d)"
trap 'rm -rf "$pending"' EXIT
messages=()
failing=0

for line in "${results[@]}"; do
  IFS='|' read -r name status summary <<<"$line"
  count=0; alerted=0; last=0
  if [ -f "$STATE_DIR/$name.state" ]; then
    IFS='|' read -r count alerted last <"$STATE_DIR/$name.state" || true
  fi
  if [ "$status" = "fail" ]; then
    failing=$((failing + 1))
    count=$((count + 1))
    log "DUSTU  $name: $summary (art arda $count)"
    if [ "$alerted" = "0" ] && [ "$count" -ge "$FAIL_THRESHOLD" ]; then
      messages+=("BOZULDU — $summary")
      alerted=1; last="$now"
    elif [ "$alerted" = "1" ] && [ $((now - last)) -ge $((REMIND_HOURS * 3600)) ]; then
      messages+=("HALA BOZUK — $summary")
      last="$now"
    fi
  else
    if [ "$alerted" = "1" ]; then
      messages+=("DUZELDI — $summary")
    fi
    count=0; alerted=0; last=0
  fi
  printf '%s|%s|%s\n' "$count" "$alerted" "$last" >"$pending/$name.state"
done

# Bu turda calismayan denetimin (or. form dusunce form-smtp) eski durumu
# oldugu gibi kalir: bilinmeyen sey "duzeldi" sayilmaz.

commit_state() { cp "$pending"/*.state "$STATE_DIR"/; }

if [ "${#messages[@]}" -eq 0 ]; then
  commit_state
  [ "$failing" -eq 0 ] && log "temiz: ${#results[@]} denetim"
  exit 0
fi

text="kurankesfi.tr izleme"$'\n'"$(printf '%s\n' "${messages[@]}")"
if notify "$text"; then
  commit_state
  exit 0
fi
exit 1
