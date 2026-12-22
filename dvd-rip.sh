#!/bin/bash
# Rip plyty DVD, potem wysuniecie plyty. Wywolywane przez udev -> dvd-rip@<dev>.service.
# Reczny test: dvd-rip /dev/sr0   (DRY_RUN=1 -> tylko skan i decyzja, bez ripu)
#
# Dwa tryby (wykrywane automatycznie po skanie plyty):
#  - FILM:   glowny tytul -> $OUT_MOVIES/<Tytul>/<Tytul>.mkv
#  - SERIAL: wszystkie odcinki (kilka tytulow o zblizonej dlugosci 15-120 min) ->
#            $OUT_SERIES/<Serial>/Season NN/<Serial> - SNNEMM.mkv
#            (nazwa serialu / sezon / numer pierwszego odcinka z etykiety plyty, np. "CZTERDZIESTOLATEK ODC1 5")
set -uo pipefail

DEV="${1:-/dev/sr0}"
HA_WEBHOOK_URL=""
[ -f /etc/dvd-rip.conf ] && . /etc/dvd-rip.conf
OUT_MOVIES="${OUT_MOVIES:-/srv/media/movies}"
OUT_SERIES="${OUT_SERIES:-/srv/media/series}"
QUALITY="${QUALITY:-20}"          # x264 RF (nizej = lepsza jakosc)
MIN_EP_SEC="${MIN_EP_SEC:-900}"   # odcinek: min 15 min
MAX_EP_SEC="${MAX_EP_SEC:-7200}"  # odcinek: max 120 min
LOG="${LOG:-/var/log/dvd-rip-last.log}"
SCAN_FILE="${SCAN_FILE:-}"        # tylko testy: gotowy wynik skanu zamiast HandBrakeCLI

log() { echo "[dvd-rip] $*"; }
notify() {
  [ -n "$HA_WEBHOOK_URL" ] || return 0
  curl -fsS -m 10 -X POST -H 'Content-Type: application/json' \
    -d "$(printf '{"title":"%s","message":"%s"}' "$1" "$2")" "$HA_WEBHOOK_URL" >/dev/null || true
}

if [ -z "${DRY_RUN:-}" ]; then
  # tylko jeden rip naraz (udev potrafi wyslac kilka zdarzen)
  exec 9>/run/dvd-rip.lock
  flock -n 9 || { log "rip juz trwa, pomijam"; exit 0; }
fi

# --- etykieta plyty ---
LABEL="${LABEL_OVERRIDE:-$(blkid -o value -s LABEL "$DEV" 2>/dev/null || true)}"
[ -z "$LABEL" ] && LABEL="DVD_$(date +%Y%m%d_%H%M%S)"
TITLE=$(echo "$LABEL" | tr '_' ' ' | sed -E 's/[^[:alnum:] .-]//g; s/ +/ /g; s/^ //; s/ $//')
[ -z "$TITLE" ] && TITLE="DVD_$(date +%Y%m%d_%H%M%S)"

# --- skan: "numer_tytulu sekundy" dla tytulow >= 10 min ---
if [ -n "$SCAN_FILE" ]; then SCAN=$(cat "$SCAN_FILE")
else SCAN=$(HandBrakeCLI -i "$DEV" -t 0 --min-duration 600 2>&1 || true); fi
TITLES=$(echo "$SCAN" | tr -d '\r' | awk '
  /^\+ title [0-9]+:/ { t=$3; sub(":","",t) }
  /^  \+ duration:/   { split($3,a,":"); print t, a[1]*3600+a[2]*60+a[3] }')

# --- wykrywanie serialu: >=3 tytuly o zblizonej dlugosci (+-30% mediany), lub 2 + slowo kluczowe w etykiecie ---
KEYWORDS='(^|[^A-Z])(ODC|ODCINEK|ODCINKI|EPIZOD|EPIZODY|EPISODE|EPISODES|SEZON|SEASON|SERIAL|SERIES)([^A-Z]|$)'
EPISODES=$(echo "$TITLES" | awk -v lo="$MIN_EP_SEC" -v hi="$MAX_EP_SEC" -v lab="$(echo "$LABEL" | tr a-z A-Z)" -v kw="$KEYWORDS" '
  $2>=lo && $2<=hi { n++; id[n]=$1; sec[n]=$2; s[n]=$2 }
  END {
    if (n<2) exit
    for (i=1;i<=n;i++) for (j=i+1;j<=n;j++) if (s[j]<s[i]) { x=s[i]; s[i]=s[j]; s[j]=x }
    med=s[int((n+1)/2)]
    for (i=1;i<=n;i++) if (sec[i]>=med*0.7 && sec[i]<=med*1.3) { c++; ep[c]=id[i] }
    long=0; for (i=1;i<=n;i++) if (sec[i]>=lo) long++
    if (c>=3 || (c==2 && lab ~ kw && c==long)) { for (i=1;i<=c;i++) printf "%s ", ep[i] }
  }')
EPISODES=$(echo $EPISODES)
N_EP=$(echo "$EPISODES" | wc -w)

if [ "$N_EP" -ge 2 ]; then MODE=serial; else MODE=film; fi
log "Etykieta: '$LABEL' -> tryb: $MODE (odcinki: ${EPISODES:-brak}); tytuly: $(echo $TITLES | tr '\n' ';')"
[ -n "${DRY_RUN:-}" ] && [ "$MODE" = film ] && { echo "MODE=$MODE"; exit 0; }

eta_to_sec() { echo "$1" | awk '{ if (match($0,/^[0-9]+h/)) { h=substr($0,1,RLENGTH-1); r=substr($0,RLENGTH+1) } else { h=0; r=$0 }
  m=0; s=0; if (match(r,/^[0-9]+m/)) { m=substr(r,1,RLENGTH-1); r=substr(r,RLENGTH+1) }
  if (match(r,/^[0-9]+s/)) s=substr(r,1,RLENGTH-1); print h*3600+m*60+s }'; }
fmt_min() { local m=$(( ($1 + 59) / 60 )); if [ "$m" -ge 60 ]; then echo "$((m/60)) godz $((m%60)) min"; else echo "${m} min"; fi; }

# rip_one <tytul|main> <plik_tmp> <czy_ogloszic 0|1>
# Zwraca kod HandBrake; po ~3% wysyla powiadomienie (czas, rozmiar) jesli czy_ogloszic=1.
rip_one() {
  local t="$1" tmp="$2" announce="$3" sel
  if [ "$t" = main ]; then sel="--main-feature"; else sel="-t $t"; fi
  HandBrakeCLI -i "$DEV" $sel -o "$tmp" -f av_mkv \
    -e x264 -q "$QUALITY" --encoder-preset medium \
    -E opus --mixdown stereo --all-audio --all-subtitles \
    --markers --no-dvdnav >"$LOG" 2>&1 &
  local hb=$! line eta pct size est secs total
  for _ in $(seq 1 60); do
    sleep 5
    kill -0 "$hb" 2>/dev/null || break
    [ "$announce" = 1 ] || continue
    line=$(tr '\r' '\n' <"$LOG" | grep 'Encoding: task' | tail -1)
    eta=$(echo "$line" | grep -o 'ETA [0-9hms]*' | cut -d' ' -f2)
    pct=$(echo "$line" | grep -oE '[0-9]+\.[0-9]+ %' | cut -d. -f1)
    if [ -n "$eta" ] && [ "${pct:-0}" -ge 3 ] && [ -s "$tmp" ]; then
      size=$(stat -c %s "$tmp")
      est=$(awk -v s="$size" -v p="$pct" -v n="$N_EP" 'BEGIN{printf "%.1f", s/p*100*(n>0?n:1)/1073741824}')
      secs=$(eta_to_sec "$eta")
      total=$(awk -v e="$secs" -v p="$pct" -v n="$N_EP" 'BEGIN{printf "%d", e + (n-1)*e*100/(100-p)}')
      if [ "$MODE" = serial ]; then
        notify "DVD: start ripu (serial)" "'$SERIES' ($N_EP odc.) ruszyl, lacznie zostalo okolo $(fmt_min "$total"), razem ok. ${est} GB. Nie wysuwaj plyty."
      else
        notify "DVD: start ripu" "Rip '$TITLE' ruszyl, zostalo okolo $(fmt_min "$secs"), plik zajmie ok. ${est} GB. Nie wysuwaj plyty."
      fi
      announce=0
    fi
  done
  wait "$hb"
}

if [ "$MODE" = serial ]; then
  # nazwa serialu: etykieta bez czesci "ODC.. / SEZON.. / DISC.. / DVD" i bez koncowych cyfr
  SERIES=$(echo "$TITLE" | sed -E 's/[ ._-]*\b(ODC|ODCINEK|ODCINKI|EPIZOD|EPIZODY|EPISODE|EPISODES|EP|SEZON|SEASON|S[0-9]+|DISC|DYSK|CD|DVD)([^A-Za-z].*)?$//I; s/[ ._-]+[0-9]+([ ._-]+[0-9]+)*$//; s/ +$//')
  [ -z "$SERIES" ] && SERIES="$TITLE"
  SERIES=$(echo "$SERIES" | tr 'A-Z' 'a-z' | awk '{for(i=1;i<=NF;i++){$i=toupper(substr($i,1,1)) substr($i,2)}}1')
  SEASON=$(echo "$TITLE" | sed -nE 's/.*\b(SEZON|SEASON)[ ._-]*([0-9]+).*/\2/Ip; s/.*\bS([0-9]{1,2})\b.*/\1/Ip' | head -1)
  SEASON=$(printf '%02d' "$((10#${SEASON:-1}))")
  FIRST=$(echo "$TITLE" | sed -nE 's/.*\b(ODC|ODCINEK|ODCINKI|EPIZOD|EPIZODY|EPISODE|EPISODES|EP)[ ._-]*([0-9]+).*/\2/Ip' | head -1)
  DEST="$OUT_SERIES/$SERIES/Season $SEASON"
  [ -n "${DRY_RUN:-}" ] && { echo "MODE=serial SERIES='$SERIES' SEASON=$SEASON FIRST=${FIRST:-auto} EPISODES=$EPISODES -> $DEST"; exit 0; }
  mkdir -p "$DEST"
  if [ -n "$FIRST" ]; then EP=$((10#$FIRST))
  else EP=$(ls "$DEST" 2>/dev/null | sed -nE 's/.*S[0-9]+E([0-9]+)\.mkv$/\1/p' | sort -n | tail -1); EP=$(( 10#${EP:-0} + 1 )); fi

  log "SERIAL '$SERIES' sezon $SEASON od odcinka $EP, tytuly: $EPISODES -> $DEST"
  OK=0; FAIL=0; DONE_LIST=""; FIRST_ANNOUNCED=1
  for t in $EPISODES; do
    while [ -e "$DEST/$SERIES - S${SEASON}E$(printf '%02d' "$EP").mkv" ]; do EP=$((EP+1)); done
    OUT="$DEST/$SERIES - S${SEASON}E$(printf '%02d' "$EP").mkv"
    TMP="$DEST/.ripping.mkv"
    log "Odcinek $EP (tytul $t) -> $OUT"
    if rip_one "$t" "$TMP" "$FIRST_ANNOUNCED" && [ -s "$TMP" ]; then
      mv "$TMP" "$OUT"; OK=$((OK+1)); DONE_LIST="$DONE_LIST E$(printf '%02d' "$EP")"
    else
      rm -f "$TMP"; FAIL=$((FAIL+1)); log "BLAD odcinka $EP (tytul $t, log: $LOG)"
    fi
    FIRST_ANNOUNCED=0
    EP=$((EP+1))
  done
  chmod -R ug+rwX,o+rX "$OUT_SERIES/$SERIES"
  if [ "$FAIL" -eq 0 ]; then
    notify "DVD: gotowe (serial)" "'$SERIES' S${SEASON}:${DONE_LIST} zripowane do $OUT_SERIES. Mozesz wlozyc nastepna plyte."
  else
    notify "DVD: gotowe z bledami (serial)" "'$SERIES': OK ${OK}, bledy ${FAIL} (${DONE_LIST}). Sprawdz log i plyte."
  fi
else
  DEST="$OUT_MOVIES/$TITLE"
  [ -e "$DEST/$TITLE.mkv" ] && DEST="$OUT_MOVIES/$TITLE ($(date +%Y%m%d_%H%M%S))"
  mkdir -p "$DEST"
  TMP="$DEST/.ripping.mkv"
  log "Start: $DEV -> $DEST/$TITLE.mkv"
  N_EP=1
  if rip_one main "$TMP" 1 && [ -s "$TMP" ]; then
    mv "$TMP" "$DEST/$TITLE.mkv"
    chmod -R ug+rwX,o+rX "$DEST"
    FINAL=$(du -h "$DEST/$TITLE.mkv" | cut -f1)
    log "OK: $TITLE ($FINAL)"
    notify "DVD: gotowe" "Plyta '$TITLE' zripowana do $OUT_MOVIES (${FINAL}). Mozesz wlozyc nastepna."
  else
    rm -f "$TMP"; rmdir "$DEST" 2>/dev/null || true
    log "BLAD ripowania '$TITLE' (log: $LOG)"
    notify "DVD: BLAD" "Nie udalo sie zripowac '$TITLE'. Wyjmij plyte i sprawdz log."
  fi
fi

eject "$DEV"
