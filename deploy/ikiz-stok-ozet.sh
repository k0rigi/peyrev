#!/usr/bin/env bash
# deploy/ikiz-stok-ozet.sh — Dijital İkiz'in Transfer stokları (MUTABAKAT / YOLDEPO vakaları) verisinin özeti
# (Sunucu işleri → ikiz-stok-ozet). Yalnız okur: her sorgu salt okunur işlemde çalışır, uygulamalara ve servislere
# dokunulmaz; ek dosyalarının içeriği okunmaz. Çıktı şifreli rapora yazılır; günlükte yalnız sayılar görünür.

set -Eeuo pipefail
export LC_ALL=C.UTF-8 LANG=C.UTF-8
genel() { printf 'GENEL: %s\n' "$*"; }
psql_oku() { PGOPTIONS='-c default_transaction_read_only=on -c statement_timeout=60s' \
  runuser -u postgres -- psql -X -q -v ON_ERROR_STOP=1 "$@"; }

mapfile -t VTLER < <(psql_oku -d postgres -At -c "SELECT datname FROM pg_database WHERE (datname = 'ikiz'
  OR datname LIKE 'ikiz\_%') AND datallowconn ORDER BY 1")
BULUNAN=0
AKTIF=0
ARSIV=0
for vt in "${VTLER[@]}"; do
  VAR=$(psql_oku -d "$vt" -At -c "SELECT to_regclass('public.stok_takip_vakalar') IS NOT NULL")
  [ "$VAR" = t ] || continue
  BULUNAN=$((BULUNAN + 1))
  echo "===== $vt"
  echo "== çekimler (son 15)"
  psql_oku -d "$vt" -c "SELECT anlik, baslangic, bitis, gelen_satir, beklenen_satir, durum FROM stok_takip_cekimler
    ORDER BY baslangic DESC LIMIT 15"
  psql_oku -d "$vt" -c "SELECT durum, count(*), min(baslangic), max(baslangic) FROM stok_takip_cekimler GROUP BY 1"
  echo "== vakalar: aktif / arşiv / manuel"
  psql_oku -d "$vt" -c "SELECT arsiv, manuel, stockplace, count(*) AS vaka, sum(totalstock) AS adet,
    round(sum(totalstock * maliyet_eur), 2) AS toplam_eur, min(olusturma) AS ilk, max(guncelleme) AS son
    FROM stok_takip_vakalar GROUP BY 1, 2, 3 ORDER BY 1, 2, 3"
  echo "== aktif vakalar: duran depo × stok yeri"
  psql_oku -d "$vt" -c "SELECT warehouse, stockplace, count(*) AS vaka, sum(totalstock) AS adet,
    round(sum(totalstock * maliyet_eur), 2) AS toplam_eur, round(avg(bekleyen_gun)) AS ort_gun, max(bekleyen_gun) AS en_uzun
    FROM stok_takip_vakalar WHERE NOT arsiv GROUP BY 1, 2 ORDER BY 5 DESC NULLS LAST"
  echo "== aktif vakalar: çıkış (gönderici) deposu × çıkış stok yeri"
  psql_oku -d "$vt" -c "SELECT coalesce(cikis_deposu, '(boş)') AS cikis_deposu, coalesce(cikis_stokyeri, '(boş)') AS cikis_stokyeri,
    count(*) AS vaka, round(sum(totalstock * maliyet_eur), 2) AS toplam_eur
    FROM stok_takip_vakalar WHERE NOT arsiv GROUP BY 1, 2 ORDER BY 3 DESC LIMIT 60"
  echo "== aktif vakalar: çıkış deposu duran depoyla aynı mı (iz bulunamamış olabilir)"
  psql_oku -d "$vt" -c "SELECT (cikis_deposu = warehouse) AS ayni_depo, (cikis_stokyeri IN ('YOLDEPO', 'MUTABAKAT')) AS cikis_ara_yer,
    count(*) FROM stok_takip_vakalar WHERE NOT arsiv GROUP BY 1, 2 ORDER BY 3 DESC"
  echo "== aktif vakalar: bekleme günü dağılımı"
  psql_oku -d "$vt" -c "SELECT CASE WHEN bekleyen_gun <= 7 THEN '0-7' WHEN bekleyen_gun <= 30 THEN '8-30'
    WHEN bekleyen_gun <= 90 THEN '31-90' WHEN bekleyen_gun <= 365 THEN '91-365' ELSE '365+' END AS aralik,
    count(*) AS vaka, round(sum(totalstock * maliyet_eur), 2) AS toplam_eur
    FROM stok_takip_vakalar WHERE NOT arsiv GROUP BY 1 ORDER BY min(bekleyen_gun)"
  echo "== aktif vakalar: son giriş tarihine göre gün (BEKLEYEN_GUN stok satırının açılışından, bu fişten)"
  psql_oku -d "$vt" -c "SELECT count(*) FILTER (WHERE son_giris_tarihi IS NULL) AS fissiz,
    count(*) FILTER (WHERE son_giris_tarihi IS NOT NULL AND (now()::date - son_giris_tarihi::date) <> bekleyen_gun) AS gun_farkli,
    count(*) AS vaka FROM stok_takip_vakalar WHERE NOT arsiv"
  echo "== aktif vakalar: durum ve açıklamalar"
  psql_oku -d "$vt" -c "SELECT durum, count(*) AS vaka,
    count(*) FILTER (WHERE gonderici_not <> '') AS gonderici_notlu, count(*) FILTER (WHERE duran_not <> '') AS duran_notlu,
    count(*) FILTER (WHERE kontrol_not <> '') AS kontrol_notlu FROM stok_takip_vakalar WHERE NOT arsiv GROUP BY 1 ORDER BY 2 DESC"
  echo "== aktif vakalar: alan doluluğu ve biçimler"
  psql_oku -d "$vt" -c "SELECT count(*) AS vaka, count(*) FILTER (WHERE batchnum <> '') AS partili,
    count(*) FILTER (WHERE batchnum LIKE '%#%') AS parti_teslimat_as, count(*) FILTER (WHERE specialstock <> '') AS ozel_stoklu,
    count(*) FILTER (WHERE maliyet_eur = 0) AS maliyetsiz, count(*) FILTER (WHERE cikis_deposu IS NULL) AS cikis_depolu_degil,
    count(*) FILTER (WHERE son_giris_fisi IS NULL) AS fissiz, count(*) FILTER (WHERE warehouse <> erp_warehouse) AS depo_elle_degisen,
    count(*) FILTER (WHERE cikis_deposu IS DISTINCT FROM erp_cikis_deposu) AS cikis_elle_degisen,
    count(*) FILTER (WHERE vaka_no > 1) AS tekrar_dusen FROM stok_takip_vakalar WHERE NOT arsiv"
  psql_oku -d "$vt" -c "SELECT split_part(son_giris_fisi, '-', 1) AS fis_turu, count(*) FROM stok_takip_vakalar
    WHERE NOT arsiv GROUP BY 1 ORDER BY 2 DESC LIMIT 20"
  psql_oku -d "$vt" -c "SELECT specialstock, count(*) FROM stok_takip_vakalar WHERE NOT arsiv GROUP BY 1 ORDER BY 2 DESC LIMIT 10"
  echo "== aynı malzeme ve parti birden çok aktif vakada (aynı transferin iki ucu olabilir)"
  psql_oku -d "$vt" -c "SELECT count(*) AS grup, sum(n) AS vaka FROM (SELECT material, batchnum, count(*) AS n
    FROM stok_takip_vakalar WHERE NOT arsiv GROUP BY 1, 2 HAVING count(*) > 1) t"
  echo "== en yüksek tutarlı 25 aktif vaka"
  psql_oku -d "$vt" -c "SELECT vaka_kodu, warehouse, stockplace, material, batchnum, totalstock, maliyet_eur,
    round(totalstock * maliyet_eur, 2) AS toplam_eur, bekleyen_gun, cikis_deposu, cikis_stokyeri, son_giris_fisi,
    son_giris_tarihi::date, durum FROM stok_takip_vakalar WHERE NOT arsiv ORDER BY totalstock * maliyet_eur DESC LIMIT 25"
  echo "== en uzun bekleyen 15 aktif vaka"
  psql_oku -d "$vt" -c "SELECT vaka_kodu, warehouse, stockplace, material, batchnum, totalstock, bekleyen_gun,
    cikis_deposu, cikis_stokyeri, son_giris_fisi, son_giris_tarihi::date FROM stok_takip_vakalar WHERE NOT arsiv
    ORDER BY bekleyen_gun DESC LIMIT 15"
  echo "== arşiv: kapanışlar (aylık)"
  psql_oku -d "$vt" -c "SELECT date_trunc('month', arsiv_tarihi)::date AS ay, count(*) FROM stok_takip_vakalar WHERE arsiv
    GROUP BY 1 ORDER BY 1 DESC LIMIT 12"
  echo "== ekler ve depo tanımları"
  psql_oku -d "$vt" -c "SELECT birim, tur, count(*), pg_size_pretty(sum(boyut)) AS boyut FROM stok_takip_ekler GROUP BY 1, 2"
  psql_oku -d "$vt" -c "SELECT erp, count(*) FROM stok_takip_depolar GROUP BY 1"
  psql_oku -d "$vt" -At -c "SELECT string_agg(ad, ', ' ORDER BY ad) FROM stok_takip_depolar"
  echo "== geçmiş: son 20 olay"
  psql_oku -d "$vt" -c "SELECT g.zaman, v.vaka_kodu, g.yazan_ad, left(g.olay, 140) AS olay FROM stok_takip_gecmis g
    JOIN stok_takip_vakalar v ON v.id = g.vaka_id ORDER BY g.zaman DESC LIMIT 20"
  A=$(psql_oku -d "$vt" -At -c "SELECT count(*) FROM stok_takip_vakalar WHERE NOT arsiv")
  R=$(psql_oku -d "$vt" -At -c "SELECT count(*) FROM stok_takip_vakalar WHERE arsiv")
  AKTIF=$((AKTIF + A))
  ARSIV=$((ARSIV + R))
done
genel "transfer stokları özeti: $BULUNAN veritabanı, $AKTIF aktif vaka, $ARSIV arşiv vaka"
