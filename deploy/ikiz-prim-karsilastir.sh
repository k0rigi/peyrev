#!/usr/bin/env bash
# deploy/ikiz-prim-karsilastir.sh — Firma ikizlerinde hesap modülünün çalışan ve önceki sürümünü aynı veriyle karşılaştırır
# (Sunucu işleri → ikiz-prim-karsilastir). Yalnız okur: ikizin kendi karşılaştırma aracı tek salt okunur işlemde çalışır;
# uygulamalara ve servislere dokunulmaz. Çıktı şifreli rapora yazılır; firmaya ait sayılar
# günlüğe düşmesin diye aracın GENEL satırları da yalnız rapora yazılır.

set -Eeuo pipefail
export LC_ALL=C.UTF-8 LANG=C.UTF-8
genel() { printf 'GENEL: %s\n' "$*"; }

BULUNAN=0
for arac in /opt/peyrev-ikiz-*/current/araclar/prim_karsilastir.py; do
  [ -f "$arac" ] || continue
  KOK=${arac%/current/*}
  KOD=${KOK#/opt/peyrev-ikiz-}
  YENI=$(readlink -f "$KOK/current")
  # Önceki sürüm: çalışandan önce kurulmuş, modülü olan en yeni sürüm.
  ESKI=""
  for d in $(ls -1dt "$KOK"/releases/*/); do
    d=${d%/}
    [ "$d" != "$YENI" ] && [ "$d" -ot "$YENI" ] && [ -f "$d/.tamam" ] && compgen -G "$d/src/*/prim_hesap.py" >/dev/null && { ESKI=$d; break; }
  done
  [ -n "$ESKI" ] || { genel "karşılaştırılacak önceki sürüm yok"; continue; }
  BULUNAN=$((BULUNAN + 1))
  echo "===== $KOD: ${ESKI##*/} → ${YENI##*/}"
  runuser -u "ikiz-$KOD" -- bash -c 'set -a; . "$1"; set +a
    PYTHONDONTWRITEBYTECODE=1 exec "$2/venv/bin/python" "$2/araclar/prim_karsilastir.py" "$3/src" "$2/src"' \
    _ "/etc/peyrev-ikiz-$KOD/ikiz.env" "$YENI" "$ESKI" </dev/null | sed "s/^GENEL: //"
done
genel "karşılaştırılan ikiz: $BULUNAN"
