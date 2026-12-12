# systemd birimleri

İki servis ayrı `kuran` kullanıcısıyla, kum havuzunda çalışır (2026-11-20; önce pm2 altında
root'tu). Yazabildikleri tek yer `/opt/kuran/var`.

| Birim | Kod | Ortam dosyası | Port |
|---|---|---|---|
| `kuran-iletisim` | `apps/iletisim` | `/etc/kuran/iletisim.env` (`FORM_*`, `SMTP_*`, `CONTACT_*`) | 127.0.0.1:4380 |
| `kuran-bot` | `apps/bot` | `/etc/kuran/bot.env` (`BOT_*`) | 127.0.0.1:4330 |

Ortam dosyaları `600 root`; systemd okur, servis kullanıcısı okuyamaz. **`.env`'de bu
anahtarlardan biri değişirse ilgili dosya da güncellenir** — servisler depo kökündeki `.env`'i
okuyamaz:

```bash
grep -E '^(FORM_|SMTP_|CONTACT_)' /opt/kuran/.env > /etc/kuran/iletisim.env
grep -E '^BOT_' /opt/kuran/.env > /etc/kuran/bot.env
chmod 600 /etc/kuran/*.env
```

## Kurulum

```bash
useradd --system --home-dir /opt/kuran/var --no-create-home --shell /usr/sbin/nologin kuran
chown -R kuran:kuran /opt/kuran/var && chmod 700 /opt/kuran/var
cp infra/systemd/kuran-*.service /etc/systemd/system/ && systemctl daemon-reload
systemctl enable --now kuran-iletisim kuran-bot
```

## Günlük işler

```bash
pnpm --filter @kuran/iletisim build && systemctl restart kuran-iletisim   # kod değişince
journalctl -u kuran-iletisim -n 50                                          # günlük
curl -s http://127.0.0.1:4380/api/iletisim/durum                            # sağlık
```

## İzleme (`kuran-izleme`)

`kuran-izleme.timer` beş dakikada bir `scripts/ops/kuran-izleme.sh` çalıştırır (root, yalnız okur;
durum `/var/lib/kuran-izleme`). Baktıkları: ana sayfa, form arka ucu + SMTP + bırakılan posta,
bot, nginx, `kuran-pg`, son yedeğin yaşı, disk, TLS bitiş tarihi. Bir denetim art arda iki tur
düşünce **bir kez** bildirir, 24 saatte bir hatırlatır, düzelince yine bir kez bildirir.

Bildirim Telegram'a, mevcut botla gider. Sohbet kimliği `/etc/kuran/izleme.env` içinde
(`IZLEME_TELEGRAM_CHAT_ID=`); **boşsa yalnız günlüğe yazar.**

```bash
cp infra/systemd/kuran-izleme.{service,timer} /etc/systemd/system/ && systemctl daemon-reload
systemctl enable --now kuran-izleme.timer

scripts/ops/kuran-izleme.sh --durum                    # şu anki durum, bildirim atmaz
journalctl -u kuran-izleme -n 30                       # geçmiş turlar
# Sohbet kimliği yazıldıktan sonra kanalı dene (belirteç ve kimlik ortamdan okunur):
set -a; . /etc/kuran/bot.env; . /etc/kuran/izleme.env; set +a; scripts/ops/kuran-izleme.sh --deneme
```

## Gece yayını (`kuran-gece-yayini`)

`kuran-gece-yayini.timer` her gece 00:05'te `scripts/ops/kuran-gece-yayini.sh` çalıştırır:
`pnpm build:web` → `pnpm run deploy` (~12 dk). Ana sayfadaki "Kur'an'da bugün" bloğu build
gününe göre seçildiği için gerekir. Depo `main` dalında değilse, çalışma ağacında commit
edilmemiş değişiklik varsa ya da başka bir build sürüyorsa **yayınlamaz** ve 1 ile çıkar.

```bash
cp infra/systemd/kuran-gece-yayini.{service,timer} /etc/systemd/system/ && systemctl daemon-reload
systemctl enable --now kuran-gece-yayini.timer

systemctl start kuran-gece-yayini      # elle bir tur (bloklar, ~12 dk)
journalctl -u kuran-gece-yayini -n 40  # son tur
```
