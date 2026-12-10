#!/usr/bin/env bash
# deploy/ikiz-konum-ozet.sh — Dijital İkiz'in konum verisinin özeti (Sunucu işleri → ikiz-konum-ozet): stok hareketleri,
# eski alan stoğu ve depo stoğunda hangi depo ve konum kodlarının geldiği, konum eşlemeleri. Yalnız okur: her sorgu
# salt okunur işlemde çalışır, uygulamalara ve servislere dokunulmaz. Çıktı şifreli rapora yazılır; günlükte yalnız
# sayılar görünür.

set -Eeuo pipefail
export LC_ALL=C.UTF-8 LANG=C.UTF-8
genel() { printf 'GENEL: %s\n' "$*"; }
psql_oku() { PGOPTIONS='-c default_transaction_read_only=on -c statement_timeout=60s' \
  runuser -u postgres -- psql -X -q -v ON_ERROR_STOP=1 "$@"; }
tablo_var() { [ "$(psql_oku -d "$1" -At -c "SELECT to_regclass('public.$2') IS NOT NULL")" = t ]; }
BICIM="regexp_replace(regexp_replace(upper(%s), '[0-9]', '9', 'g'), '[A-ZÇĞİÖŞÜ]', 'A', 'g')"
bicim() { printf "$BICIM" "$1"; }

mapfile -t VTLER < <(psql_oku -d postgres -At -c "SELECT datname FROM pg_database WHERE (datname = 'ikiz'
  OR datname LIKE 'ikiz\_%') AND datallowconn ORDER BY 1")
BULUNAN=0
for vt in "${VTLER[@]}"; do
  tablo_var "$vt" konum_eslesmesi || continue
  BULUNAN=$((BULUNAN + 1))
  echo "===== $vt"
  if tablo_var "$vt" hareketler; then
    echo "== stok hareketleri: depo (kodun / öncesi) ve yön"
    psql_oku -d "$vt" -c "SELECT yon, split_part(kod, '/', 1) AS depo, count(*) AS hareket,
      count(*) FILTER (WHERE zaman >= now() - interval '30 days') AS son_30_gun, count(DISTINCT kod) AS farkli_kod,
      min(zaman) AS ilk, max(zaman) AS son FROM (
        SELECT 'nereden' AS yon, nereden AS kod, zaman FROM hareketler WHERE nereden IS NOT NULL
        UNION ALL SELECT 'nereye', nereye, zaman FROM hareketler WHERE nereye IS NOT NULL) h
      GROUP BY 1, 2 ORDER BY 3 DESC LIMIT 60"
    echo "== hareketlerde en sık kodlar (depo başına ilk 12)"
    psql_oku -d "$vt" -c "SELECT depo, kod, n FROM (SELECT split_part(kod, '/', 1) AS depo, kod, count(*) AS n,
      row_number() OVER (PARTITION BY split_part(kod, '/', 1) ORDER BY count(*) DESC) AS s FROM (
        SELECT nereden AS kod FROM hareketler WHERE nereden IS NOT NULL UNION ALL
        SELECT nereye FROM hareketler WHERE nereye IS NOT NULL) h GROUP BY 1, 2) x WHERE s <= 12 ORDER BY 1, 3 DESC"
    echo "== hareket kodlarının biçimi (rakam 9, harf A)"
    psql_oku -d "$vt" -c "SELECT $(bicim kod) AS bicim, count(*) AS n, min(kod) AS ornek FROM (
      SELECT nereden AS kod FROM hareketler WHERE nereden IS NOT NULL UNION ALL
      SELECT nereye FROM hareketler WHERE nereye IS NOT NULL) h GROUP BY 1 ORDER BY 2 DESC LIMIT 30"
  fi
  if tablo_var "$vt" stok; then
    echo "== eski alan stoğu (stok): depo"
    psql_oku -d "$vt" -c "SELECT split_part(konum, '/', 1) AS depo, count(*) AS satir, count(DISTINCT konum) AS konum,
      min(konum) AS ornek, max(guncelleme) AS son FROM stok GROUP BY 1 ORDER BY 2 DESC LIMIT 40"
  fi
  if tablo_var "$vt" depo_stoklari; then
    echo "== depo stoğu (Canias depo stokları): harita, depo"
    psql_oku -d "$vt" -c "SELECT harita, depo, count(*) AS satir, count(*) FILTER (WHERE miktar <> 0) AS stokta,
      count(DISTINCT adres) AS adres, count(*) FILTER (WHERE adres = '*') AS rafsiz, max(cekim) AS son_cekim,
      max(guncelleme) AS son FROM depo_stoklari GROUP BY 1, 2 ORDER BY 3 DESC LIMIT 60"
    echo "== depo stoğunda adres biçimi (harita başına ilk 10)"
    psql_oku -d "$vt" -c "SELECT harita, bicim, n, ornek FROM (SELECT harita, $(bicim adres) AS bicim, count(*) AS n,
      min(adres) AS ornek, row_number() OVER (PARTITION BY harita ORDER BY count(*) DESC) AS s FROM depo_stoklari
      GROUP BY 1, 2) x WHERE s <= 10 ORDER BY 1, 3 DESC"
    psql_oku -d "$vt" -c "SELECT * FROM depo_stok_listeleri ORDER BY harita"
  fi
  echo "== konum eşlemeleri"
  psql_oku -d "$vt" -c "SELECT count(*) AS eslesme, count(DISTINCT split_part(canias, '/', 1)) AS depo, max(zaman) AS son
    FROM konum_eslesmesi"
  psql_oku -d "$vt" -c "SELECT split_part(canias, '/', 1) AS depo, count(*), min(canias || ' -> ' || yer) AS ornek
    FROM konum_eslesmesi GROUP BY 1 ORDER BY 2 DESC LIMIT 30"
  if tablo_var "$vt" olaylar; then
    echo "== son 10 günde gelen olaylar (kaynak, tür)"
    psql_oku -d "$vt" -c "SELECT kaynak_sistem, tur, count(*), max(alindi) FROM olaylar
      WHERE alindi >= now() - interval '10 days' GROUP BY 1, 2 ORDER BY 3 DESC LIMIT 40"
  fi
done
genel "konum özeti: ${#VTLER[@]} ikiz veritabanı, ${BULUNAN} tanesinde konum eşlemesi var"
