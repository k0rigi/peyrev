#!/usr/bin/env bash
# deploy/ikiz-cubic-ozet.sh — Dijital İkiz'in Cubic WMS verisinin özeti (Sunucu işleri → ikiz-cubic-ozet): depo depo
# kullanıcılar, kişilere bağlanma durumu, eşleşmeyenler ve istenen bir hesabın (CUBIC_DEPO + CUBIC_KULLANICI) kayıtları.
# Yalnız okur: her sorgu salt okunur işlemde çalışır, uygulamalara ve servislere dokunulmaz. Çıktı şifreli rapora
# yazılır (kişi adları yalnız orada); günlükte yalnız sayılar görünür.

set -Eeuo pipefail
export LC_ALL=C.UTF-8 LANG=C.UTF-8
genel() { printf 'GENEL: %s\n' "$*"; }
psql_oku() { PGOPTIONS='-c default_transaction_read_only=on -c statement_timeout=60s' \
  runuser -u postgres -- psql -X -q -v ON_ERROR_STOP=1 "$@"; }

# İncelenecek hesap (iş akışının girdisi değil, sabit örnek): depo ve kullanıcı adı Cubic'teki yazılışla.
DEPO=${CUBIC_DEPO:-ANK}
KULLANICI=${CUBIC_KULLANICI:-oguzganc}

mapfile -t VTLER < <(psql_oku -d postgres -At -c "SELECT datname FROM pg_database WHERE (datname = 'ikiz'
  OR datname LIKE 'ikiz\_%') AND datallowconn ORDER BY 1")
BULUNAN=0
for vt in "${VTLER[@]}"; do
  VAR=$(psql_oku -d "$vt" -At -c "SELECT to_regclass('public.cubic_sayaclari') IS NOT NULL")
  [ "$VAR" = t ] || continue
  BULUNAN=$((BULUNAN + 1))
  echo "===== $vt"
  echo "== iş kaynaklarının son çalışması (kaynaklar): son gönderim, son soru, kalınan yer"
  psql_oku -d "$vt" -c "SELECT sistem, son_olay, son_soru, left(son_anahtar, 60) AS son_anahtar FROM kaynaklar
    WHERE sistem ~ '(cubic|canias|prim|puantaj)' ORDER BY sistem"
  if [ "$(psql_oku -d "$vt" -At -c "SELECT to_regclass('public.prim_gunleri') IS NOT NULL")" = t ]; then
    echo "== prim kayıtları: kaynak × ay × biçim"
    psql_oku -d "$vt" -c "SELECT kaynak, date_trunc('month', gun)::date AS ay, bicim, count(*) AS kayit,
      count(DISTINCT kullanici) AS kullanici, max(gun) AS son_gun, max(gelis) AS son_gelis FROM prim_gunleri
      GROUP BY 1, 2, 3 ORDER BY 1, 2, 3"
  fi
  psql_oku -d "$vt" -v depo="$DEPO" -v kul="$KULLANICI" <<'SQL'
\echo == istenen hesabın kayıtları (son 30 gün, gün × iş tipi)
SELECT gun, belge_tipi, satir, miktar, belge, urun_cesidi, ad, zaman, guncelleme FROM cubic_sayaclari
 WHERE depo = canias_kodu(:'depo') AND kullanici = canias_kodu(:'kul') AND gun >= current_date - 30
 ORDER BY gun DESC, belge_tipi;
\echo == istenen hesabın elle bağı (cubic_kullanicilari)
SELECT c.depo, c.kullanici, c.kisi, p.ad, p.canias, c.degistiren, c.degisme FROM cubic_kullanicilari c
  LEFT JOIN personel p ON p.kod = c.kisi WHERE c.depo = canias_kodu(:'depo') AND c.kullanici = canias_kodu(:'kul');
\echo == aynı kullanıcı adı başka depolarda
SELECT depo, count(*) AS satir_sayisi, max(gun) AS son_gun, max(ad) AS ad FROM cubic_sayaclari
 WHERE kullanici = canias_kodu(:'kul') GROUP BY depo ORDER BY depo;
\echo == Cubicteki adına benzeyen ya da kullanıcı adı bu olan kişiler (birim ve birimin üst zinciri)
WITH RECURSIVE aday AS (
  SELECT p.kod, p.ad, p.canias, p.aktif, p.personel_no, a.birim FROM personel p LEFT JOIN atamalar a ON a.kisi = p.kod
   WHERE p.canias = canias_kodu(:'kul')
      OR canias_kodu(p.ad) IN (SELECT DISTINCT canias_kodu(ad) FROM cubic_sayaclari
                                WHERE depo = canias_kodu(:'depo') AND kullanici = canias_kodu(:'kul') AND ad IS NOT NULL)
      OR split_part(canias_kodu(p.ad), ' ', -1) IN (SELECT DISTINCT split_part(canias_kodu(ad), ' ', -1) FROM cubic_sayaclari
                                WHERE depo = canias_kodu(:'depo') AND kullanici = canias_kodu(:'kul') AND ad IS NOT NULL)),
zincir AS (
  SELECT d.kod AS kisi, b.kod, b.ust, b.ad, 0 AS derinlik FROM aday d JOIN birimler b ON b.kod = d.birim
  UNION ALL SELECT z.kisi, b.kod, b.ust, b.ad, z.derinlik + 1 FROM zincir z JOIN birimler b ON b.kod = z.ust)
SELECT d.kod, d.ad, d.canias, d.aktif, d.personel_no, d.birim,
       (SELECT string_agg(z.kod, ' > ' ORDER BY z.derinlik) FROM zincir z WHERE z.kisi = d.kod) AS birim_zinciri,
       (SELECT count(*) FROM cubic_kullanicilari c WHERE c.kisi = d.kod) AS elle_cubic_bagi
  FROM aday d ORDER BY d.ad;
\echo == bu kişilerin Canias iş sayaçları (son 3 gün)
SELECT s.gun, s.kullanici, s.tablo, s.belge_tipi, s.belge, s.kalem FROM is_sayaclari s
 WHERE s.kullanici IN (SELECT p.canias FROM personel p WHERE p.canias IS NOT NULL AND (p.canias = canias_kodu(:'kul')
       OR split_part(canias_kodu(p.ad), ' ', -1) IN (SELECT DISTINCT split_part(canias_kodu(ad), ' ', -1) FROM cubic_sayaclari
          WHERE depo = canias_kodu(:'depo') AND kullanici = canias_kodu(:'kul') AND ad IS NOT NULL)))
   AND s.gun >= current_date - 3 ORDER BY s.gun DESC, s.kullanici, s.tablo, s.belge_tipi;
\echo == depo depo Cubic kullanıcıları (son 30 gün): elle bağlı, kullanıcı adı bir kişininkiyle aynı, ikisi de değil
WITH k AS (SELECT depo, kullanici, max(ad) AS ad, sum(satir) AS satir, max(gun) AS son FROM cubic_sayaclari
            WHERE gun >= current_date - 30 GROUP BY 1, 2)
SELECT k.depo, count(*) AS kullanici,
       count(*) FILTER (WHERE c.kisi IS NOT NULL) AS elle_bagli,
       count(*) FILTER (WHERE c.kisi IS NULL AND EXISTS (SELECT 1 FROM personel p WHERE p.canias = k.kullanici)) AS ad_ayni_kisi_var,
       count(*) FILTER (WHERE c.kisi IS NULL AND NOT EXISTS (SELECT 1 FROM personel p WHERE p.canias = k.kullanici)) AS kullanici_adi_kimsede_yok,
       count(*) FILTER (WHERE c.kisi IS NULL AND NOT EXISTS (SELECT 1 FROM personel p WHERE p.canias = k.kullanici)
         AND (SELECT count(*) FROM personel p WHERE canias_kodu(p.ad) = canias_kodu(k.ad)) = 1) AS adi_tek_kisiye_uyan
  FROM k LEFT JOIN cubic_kullanicilari c ON c.depo = k.depo AND c.kullanici = k.kullanici
 GROUP BY 1 ORDER BY 1;
\echo == karttaki Cubic hesapları: nereden geldiğine göre (0042 sonrası)
SELECT CASE WHEN to_regclass('public.cubic_ortak_hesaplar') IS NULL THEN 'gecis-yok' ELSE 'gecis-var' END AS durum;
SELECT kaynak, count(*) AS hesap, count(DISTINCT kisi) AS kisi FROM cubic_kullanicilari GROUP BY 1 ORDER BY 1;
\echo == istenen kişinin (Cubic adı aynı olan kartlar) 12 Aralık işi: Cubic (karttaki hesaplarla) ve Canias
WITH k AS (SELECT p.kod, p.ad, p.canias FROM personel p WHERE canias_kodu(p.ad) IN (SELECT DISTINCT canias_kodu(ad)
             FROM cubic_sayaclari WHERE depo = canias_kodu(:'depo') AND kullanici = canias_kodu(:'kul') AND ad IS NOT NULL))
SELECT k.ad, c.depo, c.kullanici, s.belge_tipi, s.satir, s.miktar FROM k
  JOIN cubic_kullanicilari c ON c.kisi = k.kod
  JOIN cubic_sayaclari s ON s.depo = c.depo AND s.kullanici = c.kullanici AND s.gun = DATE '2026-12-12'
 ORDER BY 1, 2, 3, 4;
WITH k AS (SELECT p.kod, p.ad, p.canias FROM personel p WHERE canias_kodu(p.ad) IN (SELECT DISTINCT canias_kodu(ad)
             FROM cubic_sayaclari WHERE depo = canias_kodu(:'depo') AND kullanici = canias_kodu(:'kul') AND ad IS NOT NULL))
SELECT k.ad, k.canias,
       (SELECT count(*) FROM hareketler h WHERE h.kullanici = k.canias
          AND (h.zaman AT TIME ZONE 'Europe/Istanbul')::date = DATE '2026-12-12') AS stok_hareketi_12_12,
       (SELECT coalesce(sum(belge), 0) FROM is_sayaclari i WHERE i.kullanici = k.canias AND i.gun = DATE '2026-12-12')
         AS canias_belge_12_12,
       (SELECT count(*) FROM hareketler h WHERE h.kullanici = k.canias) AS stok_hareketi_toplam
  FROM k;
\echo == dört grup (etkin kişiler): hem Canias hem Cubic, yalnız Canias, yalnız Cubic, hiçbiri
WITH g AS (SELECT p.kod, p.ad, p.personel_no, p.canias IS NOT NULL AS canias,
                  (SELECT string_agg(DISTINCT b.ad, ', ') FROM atamalar a JOIN birimler b ON b.kod = a.birim
                    WHERE a.kisi = p.kod) AS birim,
                  EXISTS (SELECT 1 FROM cubic_kullanicilari c WHERE c.kisi = p.kod) AS cubic
             FROM personel p WHERE p.aktif)
SELECT CASE WHEN canias AND cubic THEN '1 hem Canias hem Cubic' WHEN canias THEN '2 yalnız Canias'
            WHEN cubic THEN '3 yalnız Cubic' ELSE '4 hiçbiri' END AS grup, count(*) AS kisi FROM g GROUP BY 1 ORDER BY 1;
\echo == dört grubun isim listesi (grup;ad;personel no;birim)
\pset format unaligned
\pset fieldsep ';'
\pset tuples_only on
WITH g AS (SELECT p.kod, p.ad, p.personel_no, p.canias IS NOT NULL AS canias,
                  (SELECT string_agg(DISTINCT b.ad, ', ') FROM atamalar a JOIN birimler b ON b.kod = a.birim
                    WHERE a.kisi = p.kod) AS birim,
                  EXISTS (SELECT 1 FROM cubic_kullanicilari c WHERE c.kisi = p.kod) AS cubic
             FROM personel p WHERE p.aktif)
SELECT CASE WHEN canias AND cubic THEN '1' WHEN canias THEN '2' WHEN cubic THEN '3' ELSE '4' END,
       ad, coalesce(personel_no, ''), coalesce(birim, '') FROM g ORDER BY 1, 2;
\pset tuples_only off
\pset format aligned
\echo == iş tipleri (son 30 gün)
SELECT belge_tipi, count(*) AS satir_sayisi, count(DISTINCT (depo, kullanici)) AS kullanici, sum(satir) AS satir,
       max(gun) AS son_gun FROM cubic_sayaclari WHERE gun >= current_date - 30 GROUP BY 1 ORDER BY 1;
SQL
  HESAP=$(psql_oku -d "$vt" -At -c "SELECT count(*) FROM cubic_sayaclari WHERE depo = canias_kodu('$DEPO')
    AND kullanici = canias_kodu('$KULLANICI')")
  genel "$vt: istenen hesabın sayaç satırı $HESAP"
done
genel "Cubic'li ikiz veritabanı: $BULUNAN"
