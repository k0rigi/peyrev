#!/usr/bin/env bash
# deploy/ikiz-pdks-ozet.sh — Dijital İkiz'in PDKS verisinin özeti (Sunucu işleri → ikiz-pdks-ozet): okuma kipi,
# eşleşmeyen numaralar, turnikeler, hiç geçişi görünmeyen personel, onaylı izinler, yan hak kuralları ve akışların son çalışması.
# Yalnız okur: her sorgu salt okunur işlemde çalışır, uygulamalara ve servislere dokunulmaz. Kişi adı yazılmaz
# (birim ve sayılar; eşleşmeyen sicil/kart numaraları; bu ayın devam özetinde yalnız baş harfler; kişi listesinde
# numara, Canias kodu ve birim). Çıktı şifreli rapora yazılır; günlükte yalnız sayılar görünür.

set -Eeuo pipefail
export LC_ALL=C.UTF-8 LANG=C.UTF-8
genel() { printf 'GENEL: %s\n' "$*"; }
psql_oku() { PGOPTIONS='-c default_transaction_read_only=on -c statement_timeout=60s' \
  runuser -u postgres -- psql -X -q -v ON_ERROR_STOP=1 "$@"; }

mapfile -t VTLER < <(psql_oku -d postgres -At -c "SELECT datname FROM pg_database WHERE (datname = 'ikiz'
  OR datname LIKE 'ikiz\_%') AND datallowconn ORDER BY 1")
BULUNAN=0
for vt in "${VTLER[@]}"; do
  VAR=$(psql_oku -d "$vt" -At -c "SELECT to_regclass('public.pdks_kayitlari') IS NOT NULL
    AND to_regclass('public.eslesmeyen') IS NOT NULL")
  [ "$VAR" = t ] || continue
  BULUNAN=$((BULUNAN + 1))
  echo "===== $vt"
  echo "== okuma kipi (kişi listesi 1000 karakteri aşarsa turnikeye göre okunur)"
  psql_oku -d "$vt" -c "WITH d AS (SELECT DISTINCT v FROM personel p, LATERAL (VALUES (p.personel_no), (p.kart)) x(v)
      WHERE p.aktif AND v IS NOT NULL AND v <> '' AND position(',' IN v) = 0)
    SELECT (SELECT count(*) FROM personel WHERE aktif) AS etkin_personel,
      (SELECT count(*) FROM personel WHERE aktif AND personel_no IS NULL AND kart IS NULL) AS numarasiz,
      (SELECT length(string_agg(v, ',')) FROM d) AS liste_karakter,
      CASE WHEN (SELECT length(string_agg(v, ',')) FROM d) > 1000 THEN 'turnike (*)' ELSE 'kisi' END AS kip"
  echo "== akışların son çalışması (kaynaklar)"
  psql_oku -d "$vt" -c "SELECT sistem, son_olay, son_soru, left(son_anahtar, 30) AS son_anahtar FROM kaynaklar
    WHERE sistem ~ '(pdks|meyer|turnike|izin)' ORDER BY sistem"
  echo "== turnikeler: anlama göre sayı ve son 30 günde geçiş"
  psql_oku -d "$vt" -c "SELECT t.anlam, count(*) AS turnike, count(*) FILTER (WHERE g.n > 0) AS gecisli,
      coalesce(sum(g.n), 0) AS gecis_30_gun FROM turnikeler t
    LEFT JOIN (SELECT kapi, count(*) AS n FROM pdks_kayitlari WHERE zaman >= now() - interval '30 days' GROUP BY kapi) g
      ON g.kapi = t.kod GROUP BY 1 ORDER BY 1"
  echo "== tanımsız turnikeler (Meyer adıyla) ve son 30 günde takip edilenlerin geçişi"
  psql_oku -d "$vt" -c "SELECT t.kod, t.meyer_ad, t.meyer_yon, coalesce(g.n, 0) AS gecis_30_gun, g.son FROM turnikeler t
    LEFT JOIN (SELECT kapi, count(*) AS n, max(zaman) AS son FROM pdks_kayitlari
      WHERE zaman >= now() - interval '30 days' GROUP BY kapi) g ON g.kapi = t.kod
    WHERE t.anlam = 'tanimsiz' ORDER BY coalesce(g.n, 0) DESC, t.kod LIMIT 300"
  echo "== saklanmayan geçişler (son 14 gün): kayitsiz = tanımlı turnikede kimseye bağlı olmayan, turnike = tanımsız"
  psql_oku -d "$vt" -c "SELECT gun, neden, sayi FROM pdks_yok_sayilan WHERE gun >= current_date - 14 ORDER BY gun DESC, neden"
  echo "== saklanan geçişler (son 14 gün)"
  psql_oku -d "$vt" -c "SELECT (zaman AT TIME ZONE 'Europe/Istanbul')::date AS gun, count(*) AS gecis,
      count(DISTINCT kisi) AS kisi, count(*) FILTER (WHERE yon IS NULL) AS yonsuz FROM pdks_kayitlari
    WHERE zaman >= now() - interval '14 days' GROUP BY 1 ORDER BY 1 DESC"
  echo "== geçiş geçmişi: ay ay ve birime göre (mavi yaka): kişi, giriş günü, o gün çıkışı da olan gün"
  psql_oku -d "$vt" -c "WITH g AS (SELECT pk.kisi, (pk.zaman AT TIME ZONE 'Europe/Istanbul')::date AS gun,
        bool_or(coalesce(t.anlam = 'giris', false) OR coalesce(pk.meyer_yon, pk.yon) = 'giris') AS giris,
        bool_or(coalesce(t.anlam = 'cikis', false) OR coalesce(pk.meyer_yon, pk.yon) = 'cikis') AS cikis
      FROM pdks_kayitlari pk LEFT JOIN turnikeler t ON t.kod = pk.kapi WHERE t.anlam IS DISTINCT FROM 'yoksay'
      GROUP BY 1, 2)
    SELECT to_char(g.gun, 'YYYY-MM') AS ay, coalesce(b.ad, '(birimsiz)') AS birim, count(DISTINCT g.kisi) AS kisi,
      count(*) FILTER (WHERE giris) AS giris_gunu, count(*) FILTER (WHERE giris AND cikis) AS cikisli_gun
    FROM g JOIN personel p ON p.kod = g.kisi AND p.tur = 'mavi' LEFT JOIN atamalar a ON a.kisi = p.kod
    LEFT JOIN birimler b ON b.kod = a.birim GROUP BY 1, 2 ORDER BY 1 DESC, 3 DESC LIMIT 200" || true
  echo "== eşleşmeyen PDKS numaraları: sayı ve turnikeye göre"
  psql_oku -d "$vt" -c "SELECT count(*) AS numara, coalesce(sum(sayi), 0) AS gorulme, min(ilk) AS ilk, max(son) AS son
    FROM eslesmeyen WHERE kaynak = 'pdks'"
  psql_oku -d "$vt" -c "SELECT coalesce(t.ad, t.meyer_ad, e.kapi, '-') AS turnike, count(*) AS numara, sum(e.sayi) AS gorulme,
      max(e.son) AS son FROM eslesmeyen e LEFT JOIN turnikeler t ON t.kod = e.kapi WHERE e.kaynak = 'pdks'
    GROUP BY 1 ORDER BY 2 DESC LIMIT 60"
  echo "== eşleşmeyen PDKS numaraları (en çok görülen 150)"
  psql_oku -d "$vt" -c "SELECT e.deger, e.sayi, e.ilk, e.son, coalesce(t.ad, t.meyer_ad, e.kapi) AS turnike
    FROM eslesmeyen e LEFT JOIN turnikeler t ON t.kod = e.kapi WHERE e.kaynak = 'pdks' ORDER BY e.sayi DESC, e.son DESC
    LIMIT 150"
  echo "== eşleşmeyen Canias kullanıcıları: sayı"
  psql_oku -d "$vt" -c "SELECT count(*) AS kullanici, max(son) AS son FROM eslesmeyen WHERE kaynak = 'canias'"
  echo "== etkin personel: hiç geçişi olmayan / bu ay olmayan (birime ve yakaya göre)"
  psql_oku -d "$vt" -c "SELECT coalesce(b.ad, '(birimsiz)') AS birim, p.tur AS yaka, count(*) AS etkin,
      count(*) FILTER (WHERE NOT EXISTS (SELECT 1 FROM pdks_kayitlari k WHERE k.kisi = p.kod)) AS hic_gecis_yok,
      count(*) FILTER (WHERE NOT EXISTS (SELECT 1 FROM pdks_kayitlari k WHERE k.kisi = p.kod
        AND k.zaman >= date_trunc('month', now()))) AS bu_ay_yok,
      count(*) FILTER (WHERE p.personel_no IS NULL) AS personel_nosuz,
      count(*) FILTER (WHERE p.kart IS NULL) AS kartsiz
    FROM personel p LEFT JOIN atamalar a ON a.kisi = p.kod LEFT JOIN birimler b ON b.kod = a.birim
    WHERE p.aktif GROUP BY 1, 2 HAVING count(*) FILTER (WHERE NOT EXISTS (SELECT 1 FROM pdks_kayitlari k
      WHERE k.kisi = p.kod AND k.zaman >= date_trunc('month', now()))) > 0 ORDER BY 5 DESC, 1 LIMIT 120"
  echo "== hiç geçişi olmayan etkin personelin numara biçimi (eşleşmeyenlerle benzerlik için)"
  psql_oku -d "$vt" -c "SELECT length(p.personel_no) AS no_uzunluk, count(*) AS kisi,
      count(*) FILTER (WHERE EXISTS (SELECT 1 FROM eslesmeyen e WHERE e.kaynak = 'pdks'
        AND ltrim(e.deger, '0') = ltrim(p.personel_no, '0'))) AS sifirsiz_eslesen
    FROM personel p WHERE p.aktif AND NOT EXISTS (SELECT 1 FROM pdks_kayitlari k WHERE k.kisi = p.kod)
    GROUP BY 1 ORDER BY 1"
  if [ "$(psql_oku -d "$vt" -At -c "SELECT to_regclass('public.izinler') IS NOT NULL")" = t ]; then
    echo "== onaylı izinler"
    psql_oku -d "$vt" -c "SELECT count(*) AS izin, count(*) FILTER (WHERE kisi IS NULL) AS kisisi_bulunamayan,
        count(*) FILTER (WHERE iptal) AS iptal, min(baslangic), max(bitis), max(guncelleme) AS son_gelen FROM izinler"
    psql_oku -d "$vt" -c "SELECT tur, sinif, count(*), count(saat) AS saatli FROM izinler GROUP BY 1, 2 ORDER BY 3 DESC LIMIT 40"
  fi
  if [ "$(psql_oku -d "$vt" -At -c "SELECT to_regclass('public.yan_hak_kurallari') IS NOT NULL")" = t ]; then
    echo "== yan hak kuralları (sürümler; kişi adı yazılmaz)"
    psql_oku -d "$vt" -c "SELECT kod, gecerli_ay, aylik_butce, hesap, yakalar, parametreler::text, aciklama, guncelleme
      FROM yan_hak_kurallari ORDER BY kod, gecerli_ay"
    echo "== çalışma takvimi"
    psql_oku -d "$vt" -c "SELECT ay, normal_gun FROM calisma_takvimi ORDER BY ay DESC LIMIT 14"
    echo "== son yan hak kayıt işlemleri"
    psql_oku -d "$vt" -c "SELECT zaman, islem, ayrinti::text FROM islem_kaydi
      WHERE islem LIKE 'yan_hak%' OR islem = 'calisma_takvimi' ORDER BY zaman DESC LIMIT 30" || true
    # Bu ay (dünden geriye, pazar hariç): mavi yakalının girişi ve izni olmayan günleri ile izinleri. Giriş, yan hak
    # ekranıyla aynı turnike anlamıyla sayılır. Kişi yalnız ad baş harfleriyle yazılır.
    echo "== bu ayın devam özeti (mavi yaka; baş harf, izinsiz gelinmeyen günler, izinler)"
    psql_oku -d "$vt" <<'SQL' || true
WITH ay AS (SELECT date_trunc('month', now() AT TIME ZONE 'Europe/Istanbul')::date AS bas,
                   (now() AT TIME ZONE 'Europe/Istanbul')::date AS bugun),
gun AS (SELECT g::date AS gun FROM ay, generate_series(ay.bas, ay.bugun - 1, interval '1 day') g
        WHERE extract(isodow FROM g) <> 7),
kisi AS (SELECT p.kod, p.ad FROM personel p WHERE p.aktif AND p.tur = 'mavi'
         AND EXISTS (SELECT 1 FROM pdks_kayitlari k WHERE k.kisi = p.kod)),
giris AS (SELECT DISTINCT pk.kisi, (pk.zaman AT TIME ZONE 'Europe/Istanbul')::date AS gun
          FROM pdks_kayitlari pk LEFT JOIN turnikeler t ON t.kod = pk.kapi, ay
          WHERE pk.zaman >= (ay.bas::timestamp AT TIME ZONE 'Europe/Istanbul')
            AND CASE WHEN t.anlam IN ('yoksay', 'cikis') THEN false WHEN t.anlam = 'giris' THEN true
                     WHEN t.anlam = 'yon' THEN coalesce(pk.meyer_yon, pk.yon) = 'giris'
                     ELSE pk.yon = 'giris' OR pk.yon IS NULL END),
izin AS (SELECT i.kisi, d::date AS gun, i.tur, i.saat FROM izinler i, ay,
         generate_series(greatest(i.baslangic, ay.bas), least(i.bitis, (ay.bas + interval '1 month')::date - 1),
                         interval '1 day') d
         WHERE NOT i.iptal AND i.kisi IS NOT NULL AND i.bitis >= ay.bas AND extract(isodow FROM d) <> 7),
satir AS (
  SELECT (SELECT string_agg(upper(left(w, 1)), '') FROM regexp_split_to_table(trim(coalesce(k.ad, '?')), '\s+') w)
           AS bas_harf,
         (SELECT string_agg(to_char(g.gun, 'DD'), ',' ORDER BY g.gun) FROM gun g
          WHERE NOT EXISTS (SELECT 1 FROM giris x WHERE x.kisi = k.kod AND x.gun = g.gun)
            AND NOT EXISTS (SELECT 1 FROM izin z WHERE z.kisi = k.kod AND z.gun = g.gun)) AS izinsiz_gelinmeyen,
         (SELECT string_agg(to_char(z.gun, 'DD') || ' ' || coalesce(z.tur, '-')
                            || coalesce(' ' || z.saat || ' sa', '')
                            || CASE WHEN EXISTS (SELECT 1 FROM giris x WHERE x.kisi = k.kod AND x.gun = z.gun)
                                    THEN ' (geldi)' ELSE '' END, ', ' ORDER BY z.gun)
          FROM izin z WHERE z.kisi = k.kod) AS izinler
  FROM kisi k)
SELECT * FROM satir WHERE izinsiz_gelinmeyen IS NOT NULL OR izinler IS NOT NULL ORDER BY bas_harf;
SQL
  fi
  # Canias kullanıcı kodlarının yazılışı (büyük/küçük harf, Türkçe harf) ve kişilerin numara–kod–birim listesi (ad yok):
  # kişi dosyası yüklenmeden önce eşleşmeyi denetlemek için.
  echo "== canias kullanıcı kodları (yazılış)"
  psql_oku -d "$vt" <<'SQL' || true
SELECT 'personel' AS kaynak, count(DISTINCT canias) AS kod,
       count(DISTINCT canias) FILTER (WHERE canias <> upper(canias) OR canias ~ '[^A-Za-z0-9_.-]') AS kucuk_ya_da_ozel
  FROM personel WHERE canias IS NOT NULL
UNION ALL SELECT 'hareketler', count(DISTINCT kullanici),
       count(DISTINCT kullanici) FILTER (WHERE kullanici <> upper(kullanici) OR kullanici ~ '[^A-Za-z0-9_.-]')
  FROM hareketler WHERE kullanici IS NOT NULL
UNION ALL SELECT 'iade_formlari', count(DISTINCT kullanici),
       count(DISTINCT kullanici) FILTER (WHERE kullanici <> upper(kullanici) OR kullanici ~ '[^A-Za-z0-9_.-]')
  FROM iade_formlari WHERE kullanici IS NOT NULL
UNION ALL SELECT 'is_sayaclari', count(DISTINCT kullanici),
       count(DISTINCT kullanici) FILTER (WHERE kullanici <> upper(kullanici) OR kullanici ~ '[^A-Za-z0-9_.-]')
  FROM is_sayaclari
UNION ALL SELECT 'eslesmeyen', count(*), count(*) FILTER (WHERE deger <> upper(deger) OR deger ~ '[^A-Za-z0-9_.-]')
  FROM eslesmeyen WHERE kaynak = 'canias';
SELECT DISTINCT kullanici AS buyuk_harfli_olmayan FROM (
  SELECT kullanici FROM hareketler UNION SELECT kullanici FROM iade_formlari UNION SELECT kullanici FROM is_sayaclari) x
 WHERE kullanici <> upper(kullanici) OR kullanici ~ '[^A-Za-z0-9_.-]' ORDER BY 1 LIMIT 40;
SQL
  echo "== kişi listesi (personel_no;canias;kart;yaka;aktif;birim — ad yazılmaz)"
  psql_oku -d "$vt" -At -F ';' -c "SELECT coalesce(p.personel_no, ''), coalesce(p.canias, ''), coalesce(p.kart, ''), p.tur,
      p.aktif, coalesce(a.birim, '') FROM personel p LEFT JOIN atamalar a ON a.kisi = p.kod ORDER BY 1, 2" || true
  echo "== eşleşmeyen canias kodları"
  psql_oku -d "$vt" -At -F ';' -c "SELECT deger, sayi, son FROM eslesmeyen WHERE kaynak = 'canias' ORDER BY son DESC" || true
  echo "== birim kodları"
  psql_oku -d "$vt" -At -F ';' -c "SELECT kod, tur, coalesce(ust, '') FROM birimler ORDER BY kod" || true
  if [ "$(psql_oku -d "$vt" -At -c "SELECT to_regclass('public.geri_okumalar') IS NOT NULL")" = t ]; then
    echo "== geçmişi yeniden okuma istekleri"
    psql_oku -d "$vt" -c "SELECT id, baslangic, durum, istendi, bitti, eklenen FROM geri_okumalar ORDER BY id DESC LIMIT 5"
  fi
  ESLESMEYEN=$(psql_oku -d "$vt" -At -c "SELECT count(*) FROM eslesmeyen WHERE kaynak = 'pdks'")
  HIC=$(psql_oku -d "$vt" -At -c "SELECT count(*) FROM personel p WHERE p.aktif AND NOT EXISTS
    (SELECT 1 FROM pdks_kayitlari k WHERE k.kisi = p.kod)")
  genel "$vt: eşleşmeyen PDKS numarası $ESLESMEYEN, hiç geçişi olmayan etkin personel $HIC"
done
genel "PDKS'li ikiz veritabanı: $BULUNAN"
