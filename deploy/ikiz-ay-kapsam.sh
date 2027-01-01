#!/usr/bin/env bash
# deploy/ikiz-ay-kapsam.sh — Firma ikizlerinde son üç bitmiş ayın verisi tam mı (Sunucu işleri → ikiz-ay-kapsam): her
# kaynaktan gün gün gelen kayıt ve kişi, depo depo kaydı olmayan iş günleri, ay ay toplamlar ve puanı etkileyen eksikler.
# Yalnız okur: her sorgu salt okunur işlemde çalışır. Kişi adı yazılmaz. Çıktı şifreli rapora yazılır; günlükte yalnız
# bulunan veritabanı sayısı görünür.

set -Eeuo pipefail
export LC_ALL=C.UTF-8 LANG=C.UTF-8
genel() { printf 'GENEL: %s\n' "$*"; }
psql_oku() { PGOPTIONS='-c default_transaction_read_only=on -c statement_timeout=60s' \
  runuser -u postgres -- psql -X -q -v ON_ERROR_STOP=0 "$@"; }

mapfile -t VTLER < <(psql_oku -d postgres -At -c "SELECT datname FROM pg_database WHERE (datname = 'ikiz'
  OR datname LIKE 'ikiz\_%') AND datallowconn ORDER BY 1")
BULUNAN=0
for vt in "${VTLER[@]}"; do
  [ "$(psql_oku -d "$vt" -At -c "SELECT to_regclass('public.prim_gunleri') IS NOT NULL")" = t ] || continue
  BULUNAN=$((BULUNAN + 1))
  echo "===== $vt"
  psql_oku -d "$vt" <<'SQL'
-- SQL-BAS
\set bas '(date_trunc(\'month\', now() AT TIME ZONE \'Europe/Istanbul\') - interval \'3 months\')::date'
\set bit 'date_trunc(\'month\', now() AT TIME ZONE \'Europe/Istanbul\')::date'
\echo == gün gün: turnike (kişi, mavi kişi), izinli, WMS (depo, hesap, satır), Canias depo işi (hesap, satır), prim WMS (depo, hesap), prim Canias (depo, hesap), stok hareketi, Canias belge (kullanıcı), iade formu, kargo
WITH g AS (SELECT d::date AS gun FROM generate_series(:bas, :bit - 1, interval '1 day') d),
pd AS (SELECT (k.zaman AT TIME ZONE 'Europe/Istanbul')::date AS gun, count(DISTINCT k.kisi) AS n,
         count(DISTINCT k.kisi) FILTER (WHERE p.tur = 'mavi') AS mavi FROM pdks_kayitlari k
         LEFT JOIN personel p ON p.kod = k.kisi GROUP BY 1),
cu AS (SELECT gun, kaynak, count(DISTINCT depo) AS depo, count(DISTINCT (depo, kullanici)) AS hesap, sum(satir) AS satir
         FROM cubic_gecerli GROUP BY 1, 2),
pr AS (SELECT gun, kaynak, count(DISTINCT depo) AS depo, count(DISTINCT (depo, kullanici)) AS hesap
         FROM prim_gunleri WHERE bicim = 2 GROUP BY 1, 2),
ha AS (SELECT (zaman AT TIME ZONE 'Europe/Istanbul')::date AS gun, count(*) AS n FROM hareketler GROUP BY 1),
be AS (SELECT gun, count(DISTINCT kullanici) AS n FROM is_sayaclari GROUP BY 1),
ia AS (SELECT (olusturma AT TIME ZONE 'Europe/Istanbul')::date AS gun, count(*) AS n FROM iade_formlari GROUP BY 1),
ka AS (SELECT cikis_gunu AS gun, count(*) AS n FROM kargolar GROUP BY 1)
SELECT g.gun, (ARRAY['Pzt','Sal','Çar','Per','Cum','Cmt','Paz'])[extract(isodow FROM g.gun)::int] AS g, pd.n AS turnike,
  pd.mavi, (SELECT count(DISTINCT i.kisi) FROM izinler i WHERE NOT i.iptal AND g.gun BETWEEN i.baslangic AND i.bitis) AS izin,
  c1.depo AS wms_d, c1.hesap AS wms_h, c1.satir AS wms_s, c2.hesap AS can_h, c2.satir AS can_s, p1.depo AS pw_d,
  p1.hesap AS pw_h, p2.depo AS pc_d, p2.hesap AS pc_h, ha.n AS hareket, be.n AS belge, ia.n AS iade, ka.n AS kargo
FROM g LEFT JOIN pd USING (gun) LEFT JOIN cu c1 ON c1.gun = g.gun AND c1.kaynak = 'CUBIC'
  LEFT JOIN cu c2 ON c2.gun = g.gun AND c2.kaynak = 'CANIAS' LEFT JOIN pr p1 ON p1.gun = g.gun AND p1.kaynak = 'CUBIC'
  LEFT JOIN pr p2 ON p2.gun = g.gun AND p2.kaynak = 'CANIAS' LEFT JOIN ha ON ha.gun = g.gun LEFT JOIN be ON be.gun = g.gun
  LEFT JOIN ia ON ia.gun = g.gun LEFT JOIN ka ON ka.gun = g.gun ORDER BY 1;
\echo == depo depo: ay, pazar dışı günlerden kaydı olmayanlar (sayaç ve prim), ay toplamları
WITH g AS (SELECT d::date AS gun FROM generate_series(:bas, :bit - 1, interval '1 day') d WHERE extract(isodow FROM d) < 7),
t AS (SELECT 'sayaç' AS tur, kaynak, depo, gun, sum(satir) AS satir, count(DISTINCT kullanici) AS h FROM cubic_gecerli
        WHERE gun >= :bas AND gun < :bit GROUP BY 2, 3, 4
      UNION ALL SELECT 'prim', kaynak, depo, gun, sum(satir), count(DISTINCT kullanici) FROM prim_gunleri
        WHERE bicim = 2 AND gun >= :bas AND gun < :bit GROUP BY 2, 3, 4),
d AS (SELECT DISTINCT tur, kaynak, depo FROM t)
SELECT d.kaynak, d.depo, d.tur, to_char(g.gun, 'YYYY-MM') AS ay, count(t.gun) AS dolu_gun, sum(t.satir) AS satir,
  round(avg(t.h), 1) AS ort_hesap, string_agg(to_char(g.gun, 'DD'), ',' ORDER BY g.gun) FILTER (WHERE t.gun IS NULL) AS bos
FROM d CROSS JOIN g LEFT JOIN t ON t.tur = d.tur AND t.kaynak = d.kaynak AND t.depo = d.depo AND t.gun = g.gun
GROUP BY 1, 2, 3, 4 ORDER BY 1, 2, 4, 3;
\echo == iş tipi başına ay: kaynak, iş, kayıt, satır, dolu gün
SELECT to_char(gun, 'YYYY-MM') AS ay, kaynak, belge_tipi, count(*) AS kayit, sum(satir) AS satir, count(DISTINCT gun) AS gun
  FROM cubic_gecerli WHERE gun >= :bas AND gun < :bit GROUP BY 1, 2, 3 ORDER BY 2, 3, 1;
\echo == sayaçta işi olup prim kaydı olmayan hesap-gün ve tersi (ay, kaynak, depo)
WITH s AS (SELECT kaynak, depo, kullanici, gun, sum(satir) AS satir FROM cubic_gecerli WHERE gun >= :bas AND gun < :bit
             AND belge_tipi NOT IN ('DINAMIK_SAYIM', 'GENEL_SAYIM', 'YUKLEME') GROUP BY 1, 2, 3, 4),
p AS (SELECT kaynak, depo, kullanici, gun, sum(satir) AS satir FROM prim_gunleri WHERE bicim = 2 AND gun >= :bas AND gun < :bit
        GROUP BY 1, 2, 3, 4)
SELECT to_char(gun, 'YYYY-MM') AS ay, kaynak, depo, count(*) FILTER (WHERE p.gun IS NULL) AS primi_yok,
  sum(s.satir) FILTER (WHERE p.gun IS NULL) AS satiri, count(*) FILTER (WHERE s.gun IS NULL) AS sayaci_yok, count(*) AS tum
  FROM s FULL JOIN p USING (kaynak, depo, kullanici, gun) GROUP BY 1, 2, 3 ORDER BY 2, 3, 1;
\echo == turnike ile iş karşılaştırması (mavi yaka, karta bağlı hesap): ay, iş günü olan kişi-gün, o gün turnikesi olmayan, kişi
WITH b AS (SELECT c.kisi, x.gun FROM prim_gunleri x JOIN cubic_kullanicilari c ON c.depo = x.depo AND c.kullanici = x.kullanici
             WHERE x.kaynak = 'CUBIC' AND x.bicim = 2
           UNION SELECT p.kod, x.gun FROM prim_gunleri x JOIN personel p ON p.canias = x.kullanici
             WHERE x.kaynak = 'CANIAS' AND x.bicim = 2),
t AS (SELECT DISTINCT kisi, (zaman AT TIME ZONE 'Europe/Istanbul')::date AS gun FROM pdks_kayitlari)
SELECT to_char(b.gun, 'YYYY-MM') AS ay, count(*) AS kisi_gun, count(*) FILTER (WHERE t.kisi IS NULL) AS turnikesiz,
  count(DISTINCT b.kisi) AS kisi, count(DISTINCT b.kisi) FILTER (WHERE t.kisi IS NULL) AS turnikesiz_kisi
FROM b JOIN personel p ON p.kod = b.kisi AND p.tur = 'mavi' LEFT JOIN t ON t.kisi = b.kisi AND t.gun = b.gun
WHERE b.gun >= :bas AND b.gun < :bit GROUP BY 1 ORDER BY 1;
\echo == turnike: ay ve birime göre mavi yaka (etkin kişi, o ay geçişi olan, kişi-gün)
WITH k AS (SELECT DISTINCT kisi, (zaman AT TIME ZONE 'Europe/Istanbul')::date AS gun FROM pdks_kayitlari)
SELECT coalesce(b.ad, '-') AS birim, count(DISTINCT p.kod) AS etkin,
  count(DISTINCT k.kisi) FILTER (WHERE k.gun < :bas + interval '1 month') AS ay1,
  count(DISTINCT k.kisi) FILTER (WHERE k.gun >= :bas + interval '1 month' AND k.gun < :bas + interval '2 months') AS ay2,
  count(DISTINCT k.kisi) FILTER (WHERE k.gun >= :bas + interval '2 months') AS ay3,
  count(k.gun) FILTER (WHERE k.gun < :bas + interval '1 month') AS kg1,
  count(k.gun) FILTER (WHERE k.gun >= :bas + interval '1 month' AND k.gun < :bas + interval '2 months') AS kg2,
  count(k.gun) FILTER (WHERE k.gun >= :bas + interval '2 months') AS kg3
FROM personel p LEFT JOIN atamalar a ON a.kisi = p.kod LEFT JOIN birimler b ON b.kod = a.birim
  LEFT JOIN k ON k.kisi = p.kod AND k.gun >= :bas AND k.gun < :bit
WHERE p.aktif AND p.tur = 'mavi' GROUP BY 1 ORDER BY 2 DESC;
\echo == izinler: ay, izin, kişisi bulunamayan, izin günü; son gelen
SELECT to_char(m, 'YYYY-MM') AS ay, count(i.kod) AS izin, count(*) FILTER (WHERE i.kisi IS NULL) AS kisisiz,
  max(i.guncelleme) AS son_gelen FROM generate_series(:bas, :bit - 1, interval '1 month') m
  LEFT JOIN izinler i ON NOT i.iptal AND i.baslangic < m + interval '1 month' AND i.bitis >= m GROUP BY 1 ORDER BY 1;
\echo == normal çalışma günü, puantaj saati, tatil, elle düzeltme
SELECT ay, normal_gun FROM calisma_takvimi ORDER BY ay DESC LIMIT 8;
SELECT to_char(gun, 'YYYY-MM') AS ay, count(*) AS puantaj FROM calisma_saatleri GROUP BY 1 ORDER BY 1;
SELECT ay, kapanis, acilis FROM prim_kapanislari ORDER BY id;
\echo == hesap eşleşmesi: ay, kaynak, prim kaydı olan hesap, karta bağlı, ortak, bağsız, bağsızların kayıt günü
WITH h AS (SELECT to_char(x.gun, 'YYYY-MM') AS ay, x.kaynak, x.depo, x.kullanici, count(DISTINCT x.gun) AS gun,
    CASE WHEN x.kaynak = 'CUBIC' THEN EXISTS (SELECT 1 FROM cubic_kullanicilari c WHERE c.depo = x.depo AND c.kullanici = x.kullanici)
         ELSE EXISTS (SELECT 1 FROM personel p WHERE p.canias = x.kullanici) END AS bagli,
    EXISTS (SELECT 1 FROM cubic_ortak_hesaplar o WHERE o.depo = x.depo AND o.kullanici = x.kullanici) AS ortak
  FROM prim_gunleri x WHERE x.bicim = 2 AND x.gun >= :bas AND x.gun < :bit GROUP BY 1, 2, 3, 4)
SELECT ay, kaynak, count(*) AS hesap, count(*) FILTER (WHERE bagli) AS bagli, count(*) FILTER (WHERE ortak) AS ortak,
  count(*) FILTER (WHERE NOT bagli AND NOT ortak) AS bagsiz, sum(gun) FILTER (WHERE NOT bagli AND NOT ortak) AS bagsiz_gun,
  sum(gun) AS tum_gun FROM h GROUP BY 1, 2 ORDER BY 2, 1;
\echo == kaynakların son çalışması
SELECT sistem, son_olay, son_soru FROM kaynaklar WHERE son_olay > now() - interval '45 days' ORDER BY sistem;
\echo == kargo cirosu: gün sayısı ve dönemlerin durumu
SELECT to_char(gun, 'YYYY-MM') AS ay, count(DISTINCT gun) AS gun, count(DISTINCT depo) AS depo FROM kargo_gelir
  WHERE gun >= :bas AND gun < :bit GROUP BY 1 ORDER BY 1;
-- SQL-SON
SQL
done
genel "incelenen ikiz veritabanı: $BULUNAN"
