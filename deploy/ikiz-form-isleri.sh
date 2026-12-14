#!/usr/bin/env bash
# deploy/ikiz-form-isleri.sh — Dijital İkiz'de bugünkü iade formu işlerinin kişilere nasıl sayıldığı (Sunucu işleri →
# ikiz-form-isleri): kullanıcı başına gelen iade satırı olayları, dokunulan formlar ve "form işlemi" sayılan durum
# değişiklikleri; sayılmayan işin nerede kaldığını görmek için. Yalnız okur (salt okunur işlem). Çıktı şifreli rapora
# yazılır (kişi adları yalnız orada); günlükte yalnız sayılar görünür.

set -Eeuo pipefail
export LC_ALL=C.UTF-8 LANG=C.UTF-8
genel() { printf 'GENEL: %s\n' "$*"; }
psql_oku() { PGOPTIONS='-c default_transaction_read_only=on -c statement_timeout=120s' \
  runuser -u postgres -- psql -X -q -v ON_ERROR_STOP=1 "$@"; }

mapfile -t VTLER < <(psql_oku -d postgres -At -c "SELECT datname FROM pg_database WHERE (datname = 'ikiz'
  OR datname LIKE 'ikiz\_%') AND datallowconn ORDER BY 1")
BULUNAN=0
for vt in "${VTLER[@]}"; do
  VAR=$(psql_oku -d "$vt" -At -c "SELECT to_regclass('public.form_durumlari') IS NOT NULL")
  [ "$VAR" = t ] || continue
  BULUNAN=$((BULUNAN + 1))
  echo "===== $vt"
  psql_oku -d "$vt" <<'SQL'
SET TIME ZONE 'Europe/Istanbul';
\echo == bugünkü iade satırı olayları: alanlar (ilk olayın anahtarları)
WITH gun AS (SELECT date_trunc('day', now()) AS bas, date_trunc('day', now()) + interval '1 day' AS son)
SELECT string_agg(k, ', ' ORDER BY k) FROM (SELECT DISTINCT jsonb_object_keys(o.veri->'veri') AS k FROM olaylar o, gun
  WHERE o.tur = 'iade_satiri' AND o.zaman >= gun.bas AND o.zaman < gun.son) x;
\echo == bugünkü durum değişiklikleri (form işlemi): toplam, kişiye bağlanan, bağlanamayan
WITH gun AS (SELECT date_trunc('day', now()) AS bas, date_trunc('day', now()) + interval '1 day' AS son),
ol AS (SELECT o.zaman, o.veri->'veri'->>'form' AS form, o.veri->'veri'->>'satir' AS satir,
              o.veri->'veri'->>'durum' AS durum, canias_kodu(o.veri->'veri'->>'kullanici') AS kul
         FROM olaylar o, gun WHERE o.tur = 'iade_satiri' AND o.zaman >= gun.bas AND o.zaman < gun.son),
gecis AS (SELECT d.form, d.durum, d.baslangic,
                 (SELECT string_agg(DISTINCT x.kul, ',') FROM ol x WHERE x.form = d.form AND x.zaman = d.baslangic) AS kul
            FROM form_durumlari d, gun WHERE d.baslangic >= gun.bas AND d.baslangic < gun.son)
SELECT durum, count(*) AS gecis, count(*) FILTER (WHERE kul IS NOT NULL) AS kullanicili,
       count(*) FILTER (WHERE kul IS NULL) AS kullanicisiz FROM gecis GROUP BY 1 ORDER BY 1;
\echo == kullanıcı başına (bugün): olay, satır, form, sayılan form işlemi, kişi
WITH gun AS (SELECT date_trunc('day', now()) AS bas, date_trunc('day', now()) + interval '1 day' AS son),
ol AS (SELECT o.zaman, o.veri->'veri'->>'form' AS form, o.veri->'veri'->>'satir' AS satir,
              o.veri->'veri'->>'durum' AS durum, canias_kodu(o.veri->'veri'->>'kullanici') AS kul
         FROM olaylar o, gun WHERE o.tur = 'iade_satiri' AND o.zaman >= gun.bas AND o.zaman < gun.son),
gecis AS (SELECT d.form, d.durum, d.baslangic,
                 (SELECT string_agg(DISTINCT x.kul, ',') FROM ol x WHERE x.form = d.form AND x.zaman = d.baslangic) AS kul
            FROM form_durumlari d, gun WHERE d.baslangic >= gun.bas AND d.baslangic < gun.son)
SELECT ol.kul, count(*) AS olay, count(DISTINCT (ol.form, ol.satir)) AS satir, count(DISTINCT ol.form) AS form,
       (SELECT count(*) FROM gecis g WHERE g.kul = ol.kul) AS sayilan_islem,
       string_agg(DISTINCT ol.durum, ',') AS durumlar, min(ol.zaman)::time(0) AS ilk, max(ol.zaman)::time(0) AS son,
       (SELECT string_agg(p.ad, ' / ') FROM personel p WHERE p.canias = ol.kul) AS kisi
  FROM ol GROUP BY ol.kul ORDER BY olay DESC LIMIT 80;
\echo == kullanıcı × form (bugün): durumlar, ilk/son değişme, o formda sayılan işlem, formu bugün değiştiren öteki kullanıcılar
\pset format unaligned
\pset fieldsep ';'
WITH gun AS (SELECT date_trunc('day', now()) AS bas, date_trunc('day', now()) + interval '1 day' AS son),
ol AS (SELECT o.zaman, o.veri->'veri'->>'form' AS form, o.veri->'veri'->>'satir' AS satir,
              o.veri->'veri'->>'durum' AS durum, canias_kodu(o.veri->'veri'->>'kullanici') AS kul
         FROM olaylar o, gun WHERE o.tur = 'iade_satiri' AND o.zaman >= gun.bas AND o.zaman < gun.son),
gecis AS (SELECT d.form, d.durum, d.baslangic,
                 (SELECT string_agg(DISTINCT x.kul, ',') FROM ol x WHERE x.form = d.form AND x.zaman = d.baslangic) AS kul
            FROM form_durumlari d, gun WHERE d.baslangic >= gun.bas AND d.baslangic < gun.son)
SELECT ol.kul, ol.form, string_agg(DISTINCT ol.durum, ',') AS durumlar, count(DISTINCT ol.satir) AS satir,
       min(ol.zaman)::time(0) AS ilk, max(ol.zaman)::time(0) AS son,
       (SELECT string_agg(g.durum::text || '@' || g.baslangic::time(0)::text, ' ') FROM gecis g
         WHERE g.form = ol.form AND g.kul = ol.kul) AS sayilan,
       (SELECT string_agg(DISTINCT x.kul, ',') FROM ol x WHERE x.form = ol.form AND x.kul IS DISTINCT FROM ol.kul) AS digerleri,
       (SELECT f.durum FROM iade_formlari f WHERE f.form = ol.form) AS simdiki_durum
  FROM ol GROUP BY ol.kul, ol.form ORDER BY ol.kul, min(ol.zaman) LIMIT 3000;
\pset format aligned
\echo == belge sayacı ve stok hareketi (bugün, kullanıcı başına)
WITH gun AS (SELECT date_trunc('day', now()) AS bas, date_trunc('day', now()) + interval '1 day' AS son)
SELECT kullanici, tablo, belge_tipi, belge, kalem FROM is_sayaclari, gun WHERE gun = gun.bas::date AND tablo <> 'CUBIC'
 ORDER BY belge DESC LIMIT 60;
WITH gun AS (SELECT date_trunc('day', now()) AS bas, date_trunc('day', now()) + interval '1 day' AS son)
SELECT kullanici, count(*) AS hareket FROM hareketler, gun WHERE zaman >= gun.bas AND zaman < gun.son
 GROUP BY 1 ORDER BY 2 DESC LIMIT 40;
SQL
  genel "$vt: form işleri raporu yazıldı ($(psql_oku -d "$vt" -At -c "SELECT count(*) FROM olaylar WHERE tur = 'iade_satiri'
    AND zaman >= date_trunc('day', now() AT TIME ZONE 'Europe/Istanbul') AT TIME ZONE 'Europe/Istanbul'") bugünkü iade satırı olayı)"
done
genel "incelenen ikiz veritabanı: $BULUNAN"
