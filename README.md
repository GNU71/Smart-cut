# Smart-cut
Taglia in modo preciso e ricodifica solo la parte iniziale e finale del file. Funziona con codifica  x264 e  x265 

# smartcut.sh - Smart Cut (taglio preciso al fotogramma con minima ricodifica)
# Supporta: H.264 (AVC) e H.265 (HEVC) in contenitori MP4/MOV/MKV.
# Gestisce automaticamente sia flussi Closed-GOP che Open-GOP.
#
# Come usarlo:
# 1. Dare i permessi di esecuzione:
#    chmod +x smartcut.sh
#
# 2. Esempio di comando:
#    ./smartcut.sh -i mio_video_h26x.mp4 -s 00:01:10.500 -e 00:04:55.040 -o output_cut_file.mp4
#
# 3. Se vuoi fare il taglio al keyframe senza ricodifica, puoi usare il classico comando ffmpeg
#
#    ffmpeg -ss 00:01:10 -to 00:04:55 -i input_h26x.mp4 -c copy output.mp4
#
#
#
# Requisiti: bash, ffmpeg (con libx264 e/o libx265), ffprobe, awk, head, sed.
