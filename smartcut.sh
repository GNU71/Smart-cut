#!/usr/bin/env bash
###
###
### Copyright (C) 2026 GNU71
###
### This program is free software: you can redistribute it and/or modify
### it under the terms of the GNU General Public License as published by
### the Free Software Foundation, either version 3 of the License, or
### (at your option) any later version.
###
### This program is distributed in the hope that it will be useful,
### but WITHOUT ANY WARRANTY; without even the implied warranty of
### MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
### GNU General Public License for more details.
###
### You should have received a copy of the GNU General Public License
### along with this program.  If not, see <https://www.gnu.org/licenses/>.
###
###
###
### Copyright (C) 2026 GNU71
###
### Questo programma è software libero: è possibile ridistribuirlo e/o
### modificarlo secondo i termini della GNU General Public License come
### pubblicata dalla Free Software Foundation, o la versione 3 della licenza
### o (a propria scelta) una versione successiva.
###
### Questo programma è distribuito nella speranza che possa essere utile,
### ma SENZA ALCUNA GARANZIA; senza neppure la garanzia implicita di
### COMMERCIABILITÀ o IDONEITÀ PER UN PARTICOLARE SCOPO.  Per maggiori
### dettagli, consultare la GNU General Public License.
###
### Dovresti aver ricevuto una copia della GNU General Public License
### insieme a questo programma.  In caso contrario, consultare
### <https://www.gnu.org/licenses/>.
###
###
###
#
#
# smartcut.sh - Smart Cut (taglio preciso al fotogramma con minima ricodifica)
# Supporta: H.264 (AVC) e H.265 (HEVC) in contenitori MP4/MOV/MKV.
# Gestisce automaticamente sia flussi Closed-GOP che Open-GOP.
#
# Come usarlo:
# 1. Dagli i permessi di esecuzione:
#    chmod +x smartcut.sh
#
# 2. Esempio di comando:
#    ./smartcut.sh -i mio_video_h265.mp4 -s 00:01:10.500 -e 00:04:55.040 -o output_cut_file.mp4
#
# 3. Se vuoi fare il taglio al keyframe senza ricodifica, puoi usare il classico comando ffmpeg
#
#    ffmpeg -ss 00:01:10 -to 00:04:55 -i input_h265.mp4 -c copy output.mp4
#
#
#
# Requisiti: bash, ffmpeg (con libx264 e/o libx265), ffprobe, awk, head, sed.

set -Eeuo pipefail
PROG=${0##*/}

die()  { echo "ERRORE: $*" >&2; exit 1; }
info() { echo "$*"; }

usage() {
  cat <<EOF
Uso: $PROG -i FILE [-s START] [-e END] [-o OUTPUT] [opzioni]

  -i FILE      video in input (H.264 o H.265/HEVC)
  -s START     inizio taglio (default 0 = inizio video)
  -e END       fine taglio, esclusiva (default = fine video)
  -o OUTPUT    file di output (default FILE_cut.mp4)
  -a MODE      audio: copy (default: copia diretta senza ricodifica)
                      enc  (ricodifica AAC: taglio preciso al campione)
  -q CRF       qualità segmenti ricodificati (default: 16 per H.264, 20 per H.265)
  -p PRESET    preset encoder x264/x265 (default medium)
  -k           mantieni i file temporanei per debug
  -h           mostra questo aiuto

Formati orario: HH:MM:SS.mmm, MM:SS.mmm, oppure SS.mmm

Esempi:
  $PROG -i video_h265.mp4 -s 00:01:10.500 -e 00:04:55.040
  $PROG -i video.mp4 -s 00:02:00 -a enc -o risultato.mp4
EOF
}

# ----------------------------------------------------------------- argomenti
IN="" START="0" END="" OUT="" AUDIO="copy" CRF="" PRESET="medium" KEEP=0
while getopts ":i:s:e:o:a:q:p:kh" opt; do
  case $opt in
    i) IN=$OPTARG ;;   s) START=$OPTARG ;;  e) END=$OPTARG ;;  o) OUT=$OPTARG ;;
    a) AUDIO=$OPTARG ;; q) CRF=$OPTARG ;;   p) PRESET=$OPTARG ;;
    k) KEEP=1 ;;        h) usage; exit 0 ;;
    :) die "l'opzione -$OPTARG richiede un valore" ;;
    *) usage; die "opzione sconosciuta: -$OPTARG" ;;
  esac
done

[ -n "$IN" ] || { usage; exit 1; }
[ -f "$IN" ] || die "il file non esiste: $IN"
case $AUDIO in copy|enc) ;; *) die "-a deve essere 'copy' oppure 'enc'" ;; esac
for c in ffmpeg ffprobe awk head sed; do command -v "$c" >/dev/null || die "comando mancante: $c"; done

[ -n "$OUT" ] || OUT="${IN%.*}_cut.mp4"
[ "$(readlink -f "$IN" 2>/dev/null || echo "$IN")" != "$(readlink -f "$OUT" 2>/dev/null || echo "$OUT")" ]   || die "l'output non può sovrascrivere l'input"

OUT_DIR=$(cd "$(dirname "$OUT")" && pwd) || die "cartella di output inesistente"
TMP=$(mktemp -d "$OUT_DIR/.smartcut.XXXXXX")
cleanup() { if [ "$KEEP" -eq 0 ]; then rm -rf "$TMP"; else echo "File temporanei in: $TMP"; fi; }
trap cleanup EXIT
trap 'echo "ERRORE: comando fallito alla riga $LINENO" >&2' ERR

FF=(ffmpeg -hide_banner -nostdin -v error -y)

# --------------------------------------------------------------- utilità awk
to_sec() {
  awk -v s="$1" 'BEGIN{n=split(s,a,":"); if(n<1||n>3) exit 1; t=0
    for(i=1;i<=n;i++){ if(a[i] !~ /^[0-9]+(\.[0-9]+)?$/) exit 1; t=t*60+a[i] }
    printf "%.6f", t}'
}
fmt_t() {
  awk -v t="$1" 'BEGIN{h=int(t/3600); m=int((t-h*3600)/60); s=t-h*3600-m*60
    if(s>=59.9995){s=0;m++} if(m>=60){m=0;h++} printf "%02d:%02d:%06.3f",h,m,s}'
}
sec2fr() { awk -v t="$1" -v n="$FPS_N" -v d="$FPS_D" 'BEGIN{printf "%d", t*n/d+0.5}'; }
fr2sec() { awk -v i="$1" -v n="$FPS_N" -v d="$FPS_D" 'BEGIN{printf "%.6f", i*d/n}'; }

# --------------------------------------------- rilevamento codec e parametri
INFO=$(ffprobe -v error -select_streams v:0 -show_entries   stream=codec_name,profile,level,pix_fmt,width,height,r_frame_rate,avg_frame_rate,time_base,has_b_frames,field_order,color_space,color_primaries,color_transfer,color_range   -of default=nw=1 "$IN") || die "ffprobe non riesce a leggere $IN"

f() { printf '%s\n' "$INFO" | awk -F= -v k="$1" '$1==k{sub(/^[^=]*=/,""); print; exit}'; }

CODEC=$(f codec_name)
ENCODERS=$(ffmpeg -hide_banner -encoders 2>/dev/null || true)

case "$CODEC" in
  h264)
    case $ENCODERS in *libx264*) ;; *) die "ffmpeg non supporta libx264" ;; esac
    VENC="libx264"
    [ -n "$CRF" ] || CRF=16
    ;;
  hevc)
    case $ENCODERS in *libx265*) ;; *) die "ffmpeg non supporta libx265" ;; esac
    VENC="libx265"
    [ -n "$CRF" ] || CRF=20
    ;;
  *)
    die "codec non supportato: $CODEC (supportati: h264, hevc)"
    ;;
esac

[[ $CRF =~ ^[0-9]+(\.[0-9]+)?$ ]] || die "-q deve essere numerico"
case $(f field_order) in progressive|unknown|"") ;; *) die "video interlacciato non supportato" ;; esac

RFR=$(f r_frame_rate); FPS_N=${RFR%/*}; FPS_D=${RFR#*/}
[[ $FPS_N =~ ^[0-9]+$ && $FPS_D =~ ^[0-9]+$ && $FPS_D -gt 0 ]] || die "frame rate non valido: $RFR"

TB=$(f time_base); TS=${TB#*/}
[[ $TS =~ ^[0-9]+$ ]] || die "time_base non valido: $TB"

PIXFMT=$(f pix_fmt)
HASB=$(f has_b_frames); [[ $HASB =~ ^[0-9]+$ ]] || HASB=2
FMT_START=$(ffprobe -v error -show_entries format=start_time -of default=nw=1:nk=1 "$IN")
[[ $FMT_START =~ ^-?[0-9.]+$ ]] || FMT_START=0

# Costruzione parametri colore e profilo per evitare sbalzi cromatici nei tagli
COLOR_ARGS=()
CS=$(f color_space); CP=$(f color_primaries); CT=$(f color_transfer); CR=$(f color_range)
[ -n "$CS" ] && [ "$CS" != "unknown" ] && COLOR_ARGS+=(-colorspace "$CS")
[ -n "$CP" ] && [ "$CP" != "unknown" ] && COLOR_ARGS+=(-color_primaries "$CP")
[ -n "$CT" ] && [ "$CT" != "unknown" ] && COLOR_ARGS+=(-color_trc "$CT")
[ -n "$CR" ] && [ "$CR" != "unknown" ] && COLOR_ARGS+=(-color_range "$CR")

PROF_RAW=$(f profile | tr '[:upper:]' '[:lower:]')
PROF_ARGS=()
if [ "$CODEC" = "h264" ]; then
  case "$PROF_RAW" in
    *baseline*) PROF_ARGS=(-profile:v baseline) ;;
    *main*)     PROF_ARGS=(-profile:v main) ;;
    *high*10*)  PROF_ARGS=(-profile:v high10) ;;
    *high*422*) PROF_ARGS=(-profile:v high422) ;;
    *high*)     PROF_ARGS=(-profile:v high) ;;
  esac
  BF=0; [ "$HASB" -gt 0 ] && BF=3
  ENC=(-c:v libx264 -preset "$PRESET" -crf "$CRF" "${PROF_ARGS[@]}" -pix_fmt "$PIXFMT" "${COLOR_ARGS[@]}" -x264-params "bframes=$BF:open-gop=0")
else
  case "$PROF_RAW" in
    *main*10*)  PROF_ARGS=(-profile:v main10) ;;
    *main*)     PROF_ARGS=(-profile:v main) ;;
  esac
  BF=0; [ "$HASB" -gt 0 ] && BF=4
  # open-gop=0 e repeat-headers=1 sono essenziali in H.265 per evitare artefatti ai punti di giunzione
  ENC=(-c:v libx265 -preset "$PRESET" -crf "$CRF" "${PROF_ARGS[@]}" -pix_fmt "$PIXFMT" "${COLOR_ARGS[@]}" -x265-params "log-level=error:bframes=$BF:open-gop=0:repeat-headers=1")
fi

# ------------------------------------------------------- analisi dei keyframe
info "Analisi keyframe in corso ($CODEC)..."
ffprobe -v error -select_streams v:0 -show_entries packet=pts_time,size,flags   -of csv=p=0 "$IN" > "$TMP/pk.csv"

# Estrae sia tutti i keyframe (all_kf.txt) sia solo quelli chiusi (closed_kf.txt)
awk -F, -v N="$FPS_N" -v D="$FPS_D" -v meta="$TMP/meta.txt" -v ckf="$TMP/closed_kf.txt" -v akf="$TMP/all_kf.txt" '
  $1!="N/A" && $1!="" { n++; p[n]=$1+0; sz[n]=$2; k[n]=($3 ~ /^K/) }
  END {
    v0=p[1]; for(i=2;i<=n;i++) if(p[i]<v0) v0=p[i]
    printf "V0=%.6f\nNPK=%d\n", v0, n > meta
    for(i=1;i<=n;i++) if(k[i]) {
      fr = int((p[i]-v0)*N/D+0.5)
      printf "%d %d\n", fr, sz[i] > akf
      ok=1; for(j=i+1;j<=i+16 && j<=n;j++) if(p[j]<p[i]) { ok=0; break }
      if(ok) printf "%d %d\n", fr, sz[i] > ckf
    }
  }' "$TMP/pk.csv"

V0=$(awk -F= '$1=="V0"{print $2}' "$TMP/meta.txt")
NPK=$(awk -F= '$1=="NPK"{print $2}' "$TMP/meta.txt")

[ -s "$TMP/all_kf.txt" ] || die "nessun keyframe trovato nel video"

GOP_TYPE="Closed-GOP"
if [ -s "$TMP/closed_kf.txt" ]; then
  KF_FILE="$TMP/closed_kf.txt"
else
  GOP_TYPE="Open-GOP"
  KF_FILE="$TMP/all_kf.txt"
fi

kf_le()   { awk -v x="$1" '$1<=x{k=$1} END{print k}' "$KF_FILE"; }
kf_gt()   { awk -v x="$1" '$1>x{print $1; exit}' "$KF_FILE"; }
kf_size() { awk -v x="$1" '$1==x{print $2; exit}' "$KF_FILE"; }

# ------------------------------------------------------------- punti di taglio
S_SEC=$(to_sec "$START") || die "tempo di inizio non valido: $START"
SF=$(sec2fr "$S_SEC")
if [ -z "$END" ]; then
  EF=$NPK
else
  E_SEC=$(to_sec "$END") || die "tempo di fine non valido: $END"
  EF=$(sec2fr "$E_SEC")
fi
[ "$EF" -le "$NPK" ] || die "fine ($END) supera la durata del video ($(fmt_t "$(fr2sec "$NPK")"))"
[ "$SF" -lt "$EF" ]  || die "l'inizio deve essere precedente alla fine"
NOUT=$((EF - SF))

# ----------------------------------------------------------- piano di divisione
KS=$(kf_le "$SF")
HEAD_A="" HEAD_B="" MID_A="" MID_B="" TAIL_A="" TAIL_B=""

if [ "$GOP_TYPE" = "Closed-GOP" ] && [ -n "$KS" ] && [ "$KS" -eq "$SF" ]; then
  C0=$SF
else
  # In caso di Open-GOP o taglio fuori keyframe, ricodifica fino al keyframe successivo
  K1=$(kf_gt "$SF")
  if [ -n "$K1" ] && [ "$K1" -lt "$EF" ]; then
    HEAD_A=$SF; HEAD_B=$K1; C0=$K1
  else
    HEAD_A=$SF; HEAD_B=$EF; C0=""
  fi
fi

if [ -n "$C0" ]; then
  if [ "$EF" -eq "$NPK" ]; then KE=$EF; else KE=$(kf_le "$EF"); fi
  [ -n "$KE" ] && [ "$KE" -gt "$C0" ] && { MID_A=$C0; MID_B=$KE; }
  [ -n "$KE" ] && [ "$EF" -gt "$KE" ] && { TAIL_A=$KE; TAIL_B=$EF; }
fi

info "Video : $(f width)x$(f height) $RFR fps | Codec: $CODEC ($VENC) | $PIXFMT | Struttura: $GOP_TYPE"
info "Taglio: $(fmt_t "$(fr2sec "$SF")") -> $(fmt_t "$(fr2sec "$EF")") | frame $SF..$((EF-1)) ($NOUT frame)"
[ -n "$HEAD_A" ] && info "  Ricodifica testa : frame $HEAD_A..$((HEAD_B-1)) ($((HEAD_B-HEAD_A)) frame)"
[ -n "$MID_A" ]  && info "  Copia diretta    : frame $MID_A..$((MID_B-1)) ($((MID_B-MID_A)) frame)"
[ -n "$TAIL_A" ] && info "  Ricodifica coda  : frame $TAIL_A..$((TAIL_B-1)) ($((TAIL_B-TAIL_A)) frame)"

# --------------------------------------------------- elaborazione dei segmenti
count_pk() { ffprobe -v error -count_packets -select_streams v:0 -show_entries stream=nb_read_packets -of csv=p=0 "$1" | sed 's/,$//'; }

enc_seg() {
  local out=$1 a=$2 b=$3 n=$(( $3 - $2 )) ss=()
  [ "$a" -gt 0 ] && ss=(-ss "$(awk -v v0="$V0" -v fs="$FMT_START" -v a="$a" -v n="$FPS_N" -v d="$FPS_D" 'BEGIN{printf "%.6f", v0-fs+(a-0.5)*d/n}')")
  "${FF[@]}" ${ss[@]+"${ss[@]}"} -i "$IN" -map 0:v:0 -an -sn -dn -frames:v "$n" \
    -vf "setpts=N*${FPS_D}/(${FPS_N}*TB)" "${ENC[@]}" -r "$RFR" -video_track_timescale "$TS" "$out"
  local got; got=$(count_pk "$out")
  [ "$got" -eq "$n" ] || die "$(basename "$out"): ottenuti $got frame invece di $n"
}

copy_seg() {
  local out=$1 a=$2 b=$3 n=$(( $3 - $2 )) ss=()
  [ "$a" -gt 0 ] && ss=(-ss "$(awk -v v0="$V0" -v fs="$FMT_START" -v a="$a" -v n="$FPS_N" -v d="$FPS_D" 'BEGIN{printf "%.6f", v0-fs+a*d/n+0.2}')")
  "${FF[@]}" ${ss[@]+"${ss[@]}"} -i "$IN" -map 0:v:0 -an -sn -dn -c copy -frames:v "$n" \
    -avoid_negative_ts make_zero -video_track_timescale "$TS" "$out"
  local got first want
  got=$(count_pk "$out")
  [ "$got" -eq "$n" ] || die "$(basename "$out"): ottenuti $got pacchetti invece di $n"
  first=$(ffprobe -v error -select_streams v:0 -show_entries packet=size -of csv=p=0 -read_intervals "%+#1" "$out" | head -1 | sed 's/,$//')
  want=$(kf_size "$a")
  [ "$first" = "$want" ] || die "$(basename "$out"): non inizia esattamente al keyframe $a"
}

PARTS=()
if [ -n "$HEAD_A" ]; then info "Ricodifica segmento iniziale..."; enc_seg "$TMP/head.mp4" "$HEAD_A" "$HEAD_B"; PARTS+=("$TMP/head.mp4"); fi
if [ -n "$MID_A" ];  then info "Copia segmento centrale...";      copy_seg "$TMP/mid.mp4" "$MID_A" "$MID_B";    PARTS+=("$TMP/mid.mp4"); fi
if [ -n "$TAIL_A" ]; then info "Ricodifica segmento finale...";   enc_seg "$TMP/tail.mp4" "$TAIL_A" "$TAIL_B"; PARTS+=("$TMP/tail.mp4"); fi

if [ "${#PARTS[@]}" -eq 1 ]; then
  cp "${PARTS[0]}" "$TMP/video.mp4"
else
  for p in "${PARTS[@]}"; do printf "file '%s'\n" "$p"; done > "$TMP/list.txt"
  "${FF[@]}" -f concat -safe 0 -i "$TMP/list.txt" -c copy "$TMP/video.mp4"
fi

# ------------------------------------------------------- audio e muxing finale
NAUD=$(ffprobe -v error -select_streams a -show_entries stream=index -of csv=p=0 "$IN" | wc -l)
MUX=("${FF[@]}" -i "$TMP/video.mp4")
MAPS=(-map 0:v:0)

if [ "$NAUD" -gt 0 ]; then
  info "Elaborazione audio ($AUDIO)..."
  A_SS=(); A_T=$(awk -v v0="$V0" -v fs="$FMT_START" -v s="$SF" -v n="$FPS_N" -v d="$FPS_D" 'BEGIN{printf "%.6f", v0-fs+s*d/n}')
  awk -v t="$A_T" 'BEGIN{exit !(t>0)}' && A_SS=(-ss "$A_T")
  DUR=$(fr2sec "$NOUT")
  if [ "$AUDIO" = copy ]; then
    A_ENC=(-c:a copy)
  else
    ABR=$(ffprobe -v error -select_streams a:0 -show_entries stream=bit_rate,sample_rate,channels -of default=nw=1 "$IN")
    br=$(awk -F= '$1=="bit_rate"{print $2}' <<<"$ABR")
    sr=$(awk -F= '$1=="sample_rate"{print $2}' <<<"$ABR")
    ch=$(awk -F= '$1=="channels"{print $2}' <<<"$ABR")
    [[ $br =~ ^[0-9]+$ ]] || br=128000; [ "$br" -lt 128000 ] && br=128000
    A_ENC=(-c:a aac -b:a "$br" -ar "${sr:-48000}" -ac "${ch:-2}")
  fi
  "${FF[@]}" ${A_SS[@]+"${A_SS[@]}"} -i "$IN" -t "$DUR" -map 0:a -vn -sn -dn "${A_ENC[@]}" "$TMP/audio.mp4"
  MUX+=(-i "$TMP/audio.mp4"); MAPS+=(-map 1:a)
fi

"${MUX[@]}" "${MAPS[@]}" -c copy -movflags +faststart "$OUT"

# ------------------------------------------------------------ verifica finale
GOT=$(count_pk "$OUT")
if [ "$GOT" -eq "$NOUT" ]; then
  info "Completato con successo: $OUT ($GOT frame esatti)"
else
  die "Verifica fallita: $GOT frame ottenuti su $NOUT attesi."
fi
