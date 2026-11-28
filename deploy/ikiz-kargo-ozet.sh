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
  echo "== işlem kaydı"
  psql_oku -d "$vt" -c "SELECT islem, count(*), max(zaman) AS son FROM islem_kaydi WHERE islem LIKE 'kargo%' GROUP BY 1"
  N=$(psql_oku -d "$vt" -At -c "SELECT count(*) FROM kargolar")
  TOPLAM=$((TOPLAM + N))
done
genel "kargo özeti: $BULUNAN veritabanı, $TOPLAM gönderi"
