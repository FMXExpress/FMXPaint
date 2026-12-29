#!/bin/bash
# GIF size/quality comparison: FMXPaint encoder vs ffmpeg + gifsicle.
# usage: bench.sh <dir with raw clips> <GifBench binary>
# clip names: <name>_<W>x<H>_<N>.rgb
D=$1; B=$2; F=/usr/local/bin/ffmpeg
P="python3 $(cd $(dirname $0) && pwd)/gifpsnr.py"
cd $D
for raw in ${CLIPS:-*.rgb}; do
  base=${raw%.rgb}; dims=$(echo $base | cut -d_ -f2); N=$(echo $base | cut -d_ -f3)
  W=${dims%x*}; H=${dims#*x}; R=${RATE:-20}; DL=$((1000/R))
  $F -v error -y -f rawvideo -pix_fmt rgb24 -s ${W}x${H} -r $R -i $raw -vf "split[a][b];[a]palettegen=stats_mode=full[p];[b][p]paletteuse" ff_$base.gif
  echo "== $base"
  printf "%-28s %10s %s\n" "ffmpeg palettegen/use" $(stat -c %s ff_$base.gif) "$($P $raw $W $H $N ff_$base.gif)"
  gifsicle -O3 ff_$base.gif -o gs3_$base.gif
  printf "%-28s %10s %s\n" "gifsicle -O3" $(stat -c %s gs3_$base.gif) "$($P $raw $W $H $N gs3_$base.gif)"
  for L in ${GSL:-30 80 150}; do
    gifsicle -O3 --lossy=$L ff_$base.gif -o gsl${L}_$base.gif
    printf "%-28s %10s %s\n" "gifsicle -O3 --lossy=$L" $(stat -c %s gsl${L}_$base.gif) "$($P $raw $W $H $N gsl${L}_$base.gif)"
  done
  out=$($B reopt ff_$base.gif fxr_$base.gif)
  printf "%-28s %10s %s  [%s]\n" "fmx reopt(ffmpeg gif) L0" $(stat -c %s fxr_$base.gif) "$($P $raw $W $H $N fxr_$base.gif)" "$(echo $out | grep -o 'ms=[0-9]*')"
  for L in ${FXL:-0 40 80 160}; do
    out=$($B enc $raw $W $H $N $DL fx${L}_$base.gif lossy=$L $FXOPTS)
    printf "%-28s %10s %s  [%s]\n" "fmx lossy=$L" $(stat -c %s fx${L}_$base.gif) "$($P $raw $W $H $N fx${L}_$base.gif)" "$(echo $out | grep -o 'ms=[0-9]*')"
  done
done
