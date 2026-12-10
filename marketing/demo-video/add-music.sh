#!/bin/sh
# Mix the music and the glass smash onto a silent render.
# Usage: ./add-music.sh renders/video.mp4 renders/video-music.mp4
set -eu
[ $# -eq 2 ] || { echo "usage: $0 in.mp4 out.mp4" >&2; exit 2; }
here=$(cd "$(dirname "$0")" && pwd)
# Music drops out from 8.3 s to 9.7 s so the glass smash (at 8.4 s) lands in silence.
ffmpeg -i "$1" -i "$here/music/peel-good.mp3" -i "$here/music/glass.mp3" -filter_complex "
  [1:a]asetnsamples=64,volume='if(lt(t,8.3),1,if(lt(t,8.4),(8.4-t)/0.1,if(lt(t,9.57),0,min((t-9.57)/0.15,1))))':eval=frame,volume=0.6[m];
  [2:a]adelay=8400:all=1,volume=0.6[g];
  [m][g]amix=inputs=2:duration=first:normalize=0,alimiter=limit=0.8:level=false,atrim=0:45[a]
" -map 0:v -map "[a]" -c:v copy -c:a aac -b:a 192k -movflags +faststart "$2"
