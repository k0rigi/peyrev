#!/usr/bin/env bash
# deploy/ikiz-kargo-ozet.sh — Dijital İkiz'in sakladığı kargo verisinin özeti (Sunucu işleri → ikiz-kargo-ozet).
# Yalnız okur: her sorgu salt okunur işlemde çalışır, uygulamalara ve servislere dokunulmaz. Bağlantı bilgisinden
# yalnız durum alanları okunur (kullanıcı adı, müşteri kodu ve şifre okunmaz). Çıktı şifreli rapora yazılır; günlükte
# yalnız sayılar görünür.

set -Eeuo pipefail
export LC_ALL=C.UTF-8 LANG=C.UTF-8
genel() { printf 'GENEL: %s\n' "$*"; }
psql_oku() { PGOPTIONS='-c default_transaction_read_only=on -c statement_timeout=60s' \
  runuser -u postgres -- psql -X -q -v ON_ERROR_STOP=1 "$@"; }

mapfile -t VTLER < <(psql_oku -d postgres -At -c "SELECT datname FROM pg_database WHERE (datname = 'ikiz'
  OR datname LIKE 'ikiz\_%') AND datallowconn ORDER BY 1")
TOPLAM=0
BULUNAN=0
for vt in "${VTLER[@]}"; do
  VAR=$(psql_oku -d "$vt" -At -c "SELECT to_regclass('public.kargolar') IS NOT NULL")
  [ "$VAR" = t ] || continue
  BULUNAN=$((BULUNAN + 1))
  echo "===== $vt"
  echo "== bağlantı durumu"
  psql_oku -d "$vt" -c "SELECT firma, ortam, yontem, etkin, son_cekim, son_basari, son_sayi, left(son_hata, 300) AS son_hata,
    guncelleme FROM kargo_baglantilari"
  if [ "$(psql_oku -d "$vt" -At -c "SELECT to_regclass('public.kargo_bildirimleri') IS NOT NULL")" = t ]; then
    echo "== bildirimle gelen kargo firmaları (City): bağlantı ve son bildirimler"
    psql_oku -d "$vt" -c "SELECT firma, firma_adi, son_bildirim, son_test, bildirim_sayisi, guncelleme FROM kargo_baglantilari
      WHERE firma <> 'aras'"
    psql_oku -d "$vt" -c "SELECT firma, olay, count(*), max(alindi) FROM kargo_bildirimleri GROUP BY 1, 2 ORDER BY 1, 2"
    psql_oku -d "$vt" -c "SELECT firma, count(*), max(son) AS son FROM kargolar GROUP BY 1"
  fi
  echo "== sayılar"
  psql_oku -d "$vt" -c "SELECT yon, durum_turu, count(*) FROM kargolar GROUP BY 1, 2 ORDER BY 1, 3 DESC"
  psql_oku -d "$vt" -c "SELECT yon, cikis_gunu, count(*) FROM kargolar GROUP BY 1, 2 ORDER BY 2 DESC, 1 LIMIT 80"
  psql_oku -d "$vt" -c "SELECT yon, count(*) AS satir, count(takip_no) AS takipli, count(entegrasyon_kodu) AS kodlu,
    count(*) FILTER (WHERE anahtar LIKE 'H:%') AS anahtarsiz, min(ilk) AS ilk, max(son) AS son FROM kargolar GROUP BY 1"
  echo "== durum metinleri"
  psql_oku -d "$vt" -c "SELECT yon, veri->>'durum' AS durum, veri->>'durum_kodu' AS kod, durum_turu, veri->>'tip' AS tip,
    count(*) FROM kargolar GROUP BY 1, 2, 3, 4, 5 ORDER BY 1, 6 DESC LIMIT 80"
  echo "== ekran alanlarının doluluğu"
  psql_oku -d "$vt" -c "SELECT yon, e.key AS alan, count(*) FILTER (WHERE e.value <> '') AS dolu, count(*) AS satir,
    count(DISTINCT e.value) AS farkli FROM kargolar, jsonb_each_text(veri) e GROUP BY 1, 2 ORDER BY 1, 2"
  echo "== ham alanlar (servisin döndürdüğü): doluluk ve en sık değerler"
  psql_oku -d "$vt" -c "WITH k AS (SELECT yon, e.key, e.value FROM kargolar, jsonb_each_text(ham) e)
    SELECT k.yon, k.key AS alan, count(*) FILTER (WHERE k.value <> '') AS dolu, count(DISTINCT k.value) AS farkli,
      (SELECT string_agg(t.v || ' x' || t.n, ' | ') FROM (SELECT left(k2.value, 40) AS v, count(*) AS n FROM k k2
        WHERE k2.yon = k.yon AND k2.key = k.key AND k2.value <> '' GROUP BY 1 ORDER BY 2 DESC LIMIT 6) t) AS en_sik
    FROM k GROUP BY k.yon, k.key ORDER BY 1, 2"
  echo "== örnek satırlar (ham)"
  psql_oku -d "$vt" -At -c "SELECT yon || ' ' || durum_turu || E'\n' || jsonb_pretty(ham) FROM (
    SELECT *, row_number() OVER (PARTITION BY yon, durum_turu ORDER BY son DESC) AS s FROM kargolar) x WHERE s <= 2"
  if [ "$(psql_oku -d "$vt" -At -c "SELECT count(*) FROM information_schema.columns WHERE table_name = 'kargolar'
      AND column_name = 'karsi_anahtar'")" = 1 ]; then
    if [ "$(psql_oku -d "$vt" -At -c "SELECT count(*) FROM information_schema.columns WHERE table_name = 'kargolar'
        AND column_name = 'depo'")" = 1 ]; then
      echo "== depolar (bizim taraftaki adın ekinden) ve kargo şubeleri"
      psql_oku -d "$vt" -c "SELECT yon, depo, count(*), string_agg(DISTINCT sube, ', ') AS kargo_subeleri FROM kargolar
        GROUP BY 1, 2 ORDER BY 1, 3 DESC"
    fi
    echo "== pano sütunları"
    psql_oku -d "$vt" -c "SELECT yon, count(*) AS satir, count(adet) AS adet, count(desi) AS desi, count(tutar) AS tutar,
      count(teslim_gunu) AS teslim_gunu, count(sube) AS sube, count(karsi_sube) AS karsi_sube,
      count(karsi_anahtar) AS karsi, count(DISTINCT karsi_anahtar) AS farkli_karsi, count(DISTINCT karsi_taraf) AS farkli_ad,
      count(odeyen) AS odeyen, count(*) FILTER (WHERE acik) AS acik, round(sum(tutar)) AS tutar_toplam,
      round(avg(teslim_gunu - cikis_gunu) FILTER (WHERE teslim_gunu IS NOT NULL), 2) AS ort_sure, max(son) AS son
      FROM kargolar GROUP BY 1"
    psql_oku -d "$vt" -c "SELECT yon, odeyen, count(*), round(sum(tutar)) AS tutar FROM kargolar GROUP BY 1, 2 ORDER BY 1, 3 DESC"
    psql_oku -d "$vt" -c "SELECT yon, teslim_gunu - cikis_gunu AS sure_gun, count(*) FROM kargolar
      WHERE teslim_gunu IS NOT NULL GROUP BY 1, 2 ORDER BY 1, 2"
    psql_oku -d "$vt" -c "SELECT yon, acik, veri->>'durum' AS durum, durum_turu, count(*) FROM kargolar
      GROUP BY 1, 2, 3, 4 ORDER BY 1, 5 DESC"
    psql_oku -d "$vt" -c "SELECT yon, left(entegrasyon_kodu, 4) AS kod_oneki, count(*) FROM kargolar
      WHERE entegrasyon_kodu IS NOT NULL GROUP BY 1, 2 ORDER BY 3 DESC LIMIT 15"
  fi
  if [ "$(psql_oku -d "$vt" -At -c "SELECT to_regclass('public.iade_formlari') IS NOT NULL")" = t ]; then
    # Gönderinin türü (satış, iadenin geri gönderimi, müşteri iadesi, depolar arası) neye bakılarak ayrılabilir?
    # n(x): adı sadeleştirir (Türkçe harf, noktalama); firmanın kendi adı "BASBUG" geçen addır.
    N="regexp_replace(translate(upper(translate(coalesce(%s, ''), 'çğıöşüÇĞİÖŞÜ', 'cgiosuCGIOSU')), 'İ', 'I'), '[^A-Z0-9]+', ' ', 'g')"
    n() { printf "$N" "$1"; }
    echo "== tür incelemesi: sipariş kodunun öneki × çıkış şubesi (giden)"
    psql_oku -d "$vt" -c "SELECT substring(entegrasyon_kodu from '^[0-9]*[A-Za-z]+') AS onek, sube, count(*),
      min(entegrasyon_kodu) AS ornek_kucuk, max(entegrasyon_kodu) AS ornek_buyuk FROM kargolar WHERE yon = 'giden'
      GROUP BY 1, 2 ORDER BY 1, 3 DESC"
    psql_oku -d "$vt" -c "SELECT entegrasyon_kodu IS NULL AS kodsuz, sube, count(*) FROM kargolar WHERE yon = 'giden'
      GROUP BY 1, 2 ORDER BY 1, 3 DESC"
    psql_oku -d "$vt" -c "SELECT yon, length(entegrasyon_kodu) AS uzunluk, substring(entegrasyon_kodu from '^[0-9]*[A-Za-z]+') AS onek,
      count(*) FROM kargolar WHERE entegrasyon_kodu IS NOT NULL GROUP BY 1, 2, 3 ORDER BY 1, 4 DESC LIMIT 30"
    echo "== gönderen (giden): firmanın kendisi mi"
    psql_oku -d "$vt" -c "SELECT veri->>'gonderici' AS gonderici, sube, count(*) FROM kargolar WHERE yon = 'giden'
      GROUP BY 1, 2 ORDER BY 3 DESC LIMIT 30"
    echo "== depolar arası adayı: giden ama alıcı firmanın kendisi / gelen ama gönderen firmanın kendisi"
    psql_oku -d "$vt" -c "SELECT yon, karsi_taraf, sube, karsi_sube, count(*), min(cikis_gunu), max(cikis_gunu) FROM kargolar
      WHERE $(n karsi_taraf) LIKE '%BASBUG%' GROUP BY 1, 2, 3, 4 ORDER BY 1, 5 DESC LIMIT 40"
    echo "== gelen: hangi depomuza geliyor (alıcı adı ve varış şubesi)"
    psql_oku -d "$vt" -c "SELECT veri->>'alici' AS alici, sube, count(*) FROM kargolar WHERE yon = 'gelen'
      GROUP BY 1, 2 ORDER BY 3 DESC LIMIT 20"
    echo "== gelen gönderenler iade formlarında müşteri olarak var mı (ad eşleşmesi)"
    psql_oku -d "$vt" -c "WITH f AS (SELECT DISTINCT btrim($(n musteri_adi)) AS ad FROM iade_formlari WHERE musteri_adi IS NOT NULL),
      k AS (SELECT yon, btrim($(n karsi_taraf)) AS ad FROM kargolar WHERE karsi_taraf IS NOT NULL)
      SELECT k.yon, count(*) AS gonderi, count(*) FILTER (WHERE f.ad IS NOT NULL) AS iade_musterisi,
        count(*) FILTER (WHERE k.ad LIKE '%BASBUG%') AS kendimiz FROM k LEFT JOIN f ON f.ad = k.ad GROUP BY 1"
    psql_oku -d "$vt" -c "SELECT count(*) AS form, count(DISTINCT musteri_adi) AS musteri, min(olusturma)::date, max(olusturma)::date,
      count(*) FILTER (WHERE olusturma > now() - interval '10 days') AS son_10_gun FROM iade_formlari"
    echo "== gelen gönderenler giden alıcıları arasında var mı (sattığımız müşteri mi)"
    psql_oku -d "$vt" -c "SELECT count(*) AS gelen, count(*) FILTER (WHERE EXISTS (SELECT 1 FROM kargolar g WHERE g.yon = 'giden'
      AND g.karsi_anahtar = k.karsi_anahtar)) AS giden_alicisi FROM kargolar k WHERE yon = 'gelen'"
    echo "== kargo kodu Canias belgelerinde geçiyor mu"
    psql_oku -d "$vt" -c "SELECT 'iade formu no' AS nerede, count(*) FROM kargolar k JOIN iade_formlari f ON f.form = k.entegrasyon_kodu
      UNION ALL SELECT 'iade satırı fatura no', count(*) FROM kargolar k WHERE EXISTS (SELECT 1 FROM iade_satirlari s
        WHERE s.fatura_no = k.entegrasyon_kodu)
      UNION ALL SELECT 'irsaliye no = form no', count(*) FROM kargolar k JOIN iade_formlari f ON f.form = k.veri->>'irsaliye_no'"
    psql_oku -d "$vt" -c "SELECT 'iade formu no' AS alan, length(form) AS uzunluk, substring(form from '^[0-9]*[A-Za-z]*') AS onek, count(*),
        min(form) AS ornek FROM iade_formlari GROUP BY 2, 3
      UNION ALL SELECT 'fatura no', length(fatura_no), substring(fatura_no from '^[0-9]*[A-Za-z]*'), count(*), min(fatura_no)
        FROM iade_satirlari WHERE fatura_no IS NOT NULL GROUP BY 2, 3 ORDER BY 1, 4 DESC LIMIT 30"
    psql_oku -d "$vt" -c "SELECT iade_sonrasi, count(*) FROM iade_satirlari GROUP BY 1 ORDER BY 2 DESC LIMIT 15"
    psql_oku -d "$vt" -c "SELECT sube, count(*) FROM iade_formlari GROUP BY 1 ORDER BY 2 DESC LIMIT 20"
    psql_oku -d "$vt" -c "SELECT * FROM subeler ORDER BY 1 LIMIT 40"
    echo "== gelen gönderenler: gevşek eşleşme (adın ilk iki kelimesi) iade müşterisi / tedarikçi / giden alıcısı"
    psql_oku -d "$vt" -c "WITH ilk AS (SELECT 1),
      m AS (SELECT DISTINCT array_to_string((regexp_split_to_array(btrim($(n musteri_adi)), ' '))[1:2], ' ') AS a FROM iade_formlari),
      t AS (SELECT DISTINCT array_to_string((regexp_split_to_array(btrim($(n tedarikci_adi)), ' '))[1:2], ' ') AS a FROM iade_satirlari),
      g AS (SELECT DISTINCT array_to_string((regexp_split_to_array(karsi_anahtar, ' '))[1:2], ' ') AS a FROM kargolar WHERE yon = 'giden'),
      k AS (SELECT array_to_string((regexp_split_to_array(karsi_anahtar, ' '))[1:2], ' ') AS a, karsi_anahtar FROM kargolar WHERE yon = 'gelen')
      SELECT count(*) AS gelen, count(*) FILTER (WHERE k.a IN (SELECT a FROM m)) AS iade_musterisi,
        count(*) FILTER (WHERE k.a IN (SELECT a FROM t)) AS tedarikci, count(*) FILTER (WHERE k.a IN (SELECT a FROM g)) AS giden_alicisi,
        count(*) FILTER (WHERE k.karsi_anahtar LIKE '%BASBUG%') AS kendimiz FROM k"
    echo "== gelen: en sık gönderenler ve hangi listede bulundukları"
    psql_oku -d "$vt" -c "WITH m AS (SELECT DISTINCT btrim($(n musteri_adi)) AS a FROM iade_formlari),
        t AS (SELECT DISTINCT btrim($(n tedarikci_adi)) AS a FROM iade_satirlari),
        k AS (SELECT karsi_taraf, karsi_anahtar, veri->>'odeme_tipi' AS odeme, count(*) AS gonderi,
          array_to_string((regexp_split_to_array(karsi_anahtar, ' '))[1:2], ' ') AS bas FROM kargolar WHERE yon = 'gelen'
          GROUP BY 1, 2, 3 ORDER BY 4 DESC LIMIT 25)
      SELECT k.karsi_taraf, k.gonderi, k.odeme, EXISTS (SELECT 1 FROM m WHERE m.a LIKE k.bas || '%') AS musteri,
        EXISTS (SELECT 1 FROM t WHERE t.a LIKE k.bas || '%') AS tedarikci FROM k ORDER BY 2 DESC"
    echo "== gelen: gönderen şube ve şehir (müşteri iadesi mi, tedarikçi mi)"
    psql_oku -d "$vt" -c "SELECT veri->>'sehir' AS sehir, count(*) FROM kargolar WHERE yon = 'gelen' GROUP BY 1 ORDER BY 2 DESC"
    psql_oku -d "$vt" -c "SELECT desi, count(*) FROM kargolar WHERE yon = 'gelen' GROUP BY 1 ORDER BY 2 DESC LIMIT 12"
    echo "== giden: kodlu / kısa kodlu / kodsuz gönderilerin farkı"
    psql_oku -d "$vt" -c "SELECT CASE WHEN entegrasyon_kodu IS NULL THEN 'kodsuz' WHEN entegrasyon_kodu ~ '^[A-Z]{2}A0[0-9]{9}$' THEN 'şube kodu (XXA0…)'
        WHEN entegrasyon_kodu LIKE '01IF%' THEN '01IF' WHEN length(entegrasyon_kodu) <= 5 THEN 'kısa sayı' ELSE 'diğer: ' || left(entegrasyon_kodu, 4) END AS tur,
        count(*), round(avg(desi), 1) AS ort_desi, round(avg(tutar), 2) AS ort_tutar, count(DISTINCT karsi_anahtar) AS alici,
        count(*) FILTER (WHERE odeyen = 'alici') AS alici_oder, count(*) FILTER (WHERE veri->>'tip' <> 'Normal') AS normal_disi,
        count(*) FILTER (WHERE karsi_anahtar LIKE '%BASBUG%') AS kendimize,
        round(avg(adet), 2) AS ort_adet FROM kargolar WHERE yon = 'giden' GROUP BY 1 ORDER BY 2 DESC"
    psql_oku -d "$vt" -c "SELECT CASE WHEN entegrasyon_kodu IS NULL THEN 'kodsuz' ELSE 'kısa: ' || entegrasyon_kodu END AS kod, sube,
        left(karsi_taraf, 40) AS alici, desi, tutar, veri->>'cikis' AS cikis FROM kargolar
      WHERE yon = 'giden' AND (entegrasyon_kodu IS NULL OR length(entegrasyon_kodu) <= 5 OR entegrasyon_kodu ~ '^(01D|AS)')
      ORDER BY 1, 2 LIMIT 45"
    echo "== giden alıcıları: son 30 günde iade formu açılmış müşteri mi (kodlu ve kodsuz ayrı)"
    psql_oku -d "$vt" -c "WITH f AS (SELECT DISTINCT btrim($(n musteri_adi)) AS a FROM iade_formlari WHERE olusturma > now() - interval '30 days')
      SELECT entegrasyon_kodu IS NULL OR length(entegrasyon_kodu) <= 5 AS kodsuz_ya_da_kisa, count(*),
        count(*) FILTER (WHERE karsi_anahtar IN (SELECT a FROM f)) AS son30_iadesi_var FROM kargolar WHERE yon = 'giden' GROUP BY 1"
    psql_oku -d "$vt" -c "SELECT tur, count(*), max(zaman) FROM olaylar WHERE zaman > now() - interval '3 days' GROUP BY 1 ORDER BY 2 DESC"
    psql_oku -d "$vt" -c "SELECT tablo, belge_tipi, count(*), sum(belge) AS belge FROM is_sayaclari WHERE gun > now() - interval '30 days'
      GROUP BY 1, 2 ORDER BY 4 DESC LIMIT 25"
  fi
  echo "== işlem kaydı"
  psql_oku -d "$vt" -c "SELECT islem, count(*), max(zaman) AS son FROM islem_kaydi WHERE islem LIKE 'kargo%' GROUP BY 1"
  N=$(psql_oku -d "$vt" -At -c "SELECT count(*) FROM kargolar")
  TOPLAM=$((TOPLAM + N))
done
# Kargo firmalarının ikize gelen istekleri (webhook) ve ikiz servisinin kargo kayıtları: bağlantı sorunlarını ayırmak için.
echo "===== web sunucusu: kargo webhook istekleri (son 3 gün)"
mapfile -t KAYITLAR < <(find /usr/local/lsws -path '*logs*' -name '*access*' -mtime -3 -type f 2>/dev/null)
WEBHOOK=0
for kayit in "${KAYITLAR[@]}"; do
  satirlar=$(grep -h 'api/kargo/city/webhook' "$kayit" 2>/dev/null | tail -n 30 || true)
  if [ -n "$satirlar" ]; then
    echo "-- $kayit"
    printf '%s\n' "$satirlar"
    WEBHOOK=$((WEBHOOK + $(printf '%s\n' "$satirlar" | wc -l)))
  fi
done
[ "${#KAYITLAR[@]}" -gt 0 ] || echo "erişim kaydı bulunamadı"
echo "===== ikiz servisleri: kargo kayıtları (son 3 gün)"
journalctl -u 'peyrev-ikiz*' --since '-3 days' --no-pager 2>/dev/null | grep -iE 'kargo|aras|city' | tail -n 40 || true
genel "kargo özeti: $BULUNAN veritabanı, $TOPLAM gönderi, webhook isteği $WEBHOOK"
