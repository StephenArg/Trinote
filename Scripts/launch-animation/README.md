# Launch animation

`Trinote/Resources/LaunchAnimation.mp4` is drawn by code: 0.8 seconds, 48 frames, 1200 × 1600 points, no sound. Three
brush strokes sweep in and open into the leaves, whose veins then grow outwards: the logo.

- `prepare.py` cuts the logo into the parts that move.
- `animation.html` draws the picture for a moment between 0 and 0.7 (a WebGL shader; the times in `main` are moments, not
  seconds).
- `render.mjs` saves the frames through a headless Chromium. The length is `SECONDS` in there.

The corners must stay exactly the color `LaunchScreenBackground` (#2E2B2C), and everything has to fade before the
picture's sides: on an iPad the clip is narrower than the screen.

To render it again, from the repository's root (`WORK` is any empty folder):

```sh
python3 -m venv $WORK/venv && $WORK/venv/bin/pip install numpy scipy pillow
mkdir -p $WORK/data && $WORK/venv/bin/python Scripts/launch-animation/prepare.py \
  Trinote/Resources/Assets.xcassets/BootstrapAppIcon.imageset/bootstrap-icon-transparent.png $WORK/data
cp Scripts/launch-animation/{animation.html,render.mjs} $WORK/ && (cd $WORK && npm install playwright-core)
CHROMIUM=/path/to/chrome-headless-shell node $WORK/render.mjs $WORK/data $WORK/frames 1200 1600
ffmpeg -framerate 60 -i $WORK/frames/f%03d.png -vf "scale=out_color_matrix=bt709:out_range=tv,format=yuv420p,setparams=colorspace=bt709:color_primaries=bt709:color_trc=iec61966-2-1:range=tv" \
  -c:v libx264 -preset veryslow -tune animation -crf 14 -profile:v high -g 60 -an -movflags +faststart Trinote/Resources/LaunchAnimation.mp4
```

Add times to the end of the `render.mjs` line (`… 1200 1600 0.3 0.62`) to draw only those moments.
