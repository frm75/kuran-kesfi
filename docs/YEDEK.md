# Yedek ve geri yükleme

Gecelik yerel yedek: `scripts/ops/kuran-backup.sh`, cron `/etc/cron.d/kuran-backup` (03:20),
günlük `/var/log/kuran-backup.log`. Hedef `/opt/kuran-yedek/` (`700 root`), 14 gün tutulur.

**Yerel yedek aynı diskte durur.** `db:reset`, bozulma ve yanlış silmeye karşı korur; disk
kaybına karşı korumaz. Disk kaybı için sunucu dışı kopya vardır (aşağıda).

## Sunucu dışı kopya

`scripts/ops/kuran-offsite.sh`; gecelik yedeğin sonunda `kuran-backup.sh` çağırır. O gecenin
yedeğini `gpg` ile (AES256, simetrik) şifreler ve **özel** bir R2 kovasına yükler:
`gunluk/<zaman>.tar.gpg`, `cache/cache-<imza>.tar.gz.gpg`. Medya kovası
`medya.kurankesfi.tr` üzerinden herkese açıktır; yedek oraya konmaz.

Ayar `/etc/kuran/yedek.env` (`600 root`): `YEDEK_PASSPHRASE`, `YEDEK_R2_ACCOUNT_ID`,
`YEDEK_R2_BUCKET`, `YEDEK_R2_ACCESS_KEY_ID`, `YEDEK_R2_SECRET_ACCESS_KEY`. `YEDEK_R2_*` boşken
betik "yapilandirilmamis" yazıp 0 ile çıkar; yerel yedek etkilenmez. Yükleme başarısız olursa
gecelik yedek hata ile biter ve `kuran-izleme` "yedek-dis" denetimi uyarır.

**Parola sunucuda durur; bir kopyası sunucu dışında saklanmalıdır.** Sunucu giderse parolasız
yedek açılamaz. Kovada eski nesneleri betik silmez; R2 yaşam döngüsü kuralı önerilir
(`gunluk/` için 30 gün).

Geri indirme (şifreyi de açar):

```bash
sudo scripts/ops/kuran-offsite.sh --indir gunluk/<zaman>.tar.gpg /tmp/yedek.tar
```

**Durum (2026-12-12):** betik ve ayar dosyası kurulu, kova bilgileri boş. Şifreleme, yükleme,
indirme ve şifre açma medya kovasında geçici bir nesneyle denendi (nesne silindi); özel kovaya
gerçek yükleme kova açılınca denenecek.

`media/` yedeklenmez: R2'de durur (`pnpm media:r2:check`).

## Geri yükleme

```bash
Y=/opt/kuran-yedek/<zaman>

# SQLite — önce servisi durdur, WAL dosyalarını kaldır
systemctl stop kuran-iletisim
rm -f var/iletisim.sqlite-wal var/iletisim.sqlite-shm
zcat $Y/iletisim.sqlite.gz > var/iletisim.sqlite && chmod 600 var/iletisim.sqlite
systemctl start kuran-iletisim       # bot için aynısı: kuran-bot, bot.sqlite

# PostgreSQL — boş veritabanına
pnpm db:up
docker exec -i kuran-pg sh -c 'pg_restore --clean --if-exists -U "$POSTGRES_USER" -d "$POSTGRES_DB"' < $Y/postgres.dump

# .env
install -m 600 $Y/env .env

# cache/
tar -C /opt/kuran -xzf /opt/kuran-yedek/cache/cache-<iz>.tar.gz
```

PostgreSQL türetilmiş kopyadır: yedek yoksa `data:*` içe aktarmaları ve `content:import`
ile yeniden kurulabilir, ama bu `cache/` içindeki ham kaynaklara bağlıdır.
