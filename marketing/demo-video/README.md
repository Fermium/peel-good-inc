# Peel Good Inc. demo video

Source for the 45 second product demo (1920x1080, 30 fps) and its music. It is a [HyperFrames](https://hyperframes.heygen.com) composition: `index.html` holds all the scenes and animation, `assets/` holds the screen recordings, screenshots and logos it uses.

## Install

You need Node.js (checked with 26), npm and FFmpeg:

```sh
brew install node ffmpeg
```

There is nothing else to install. `npx` fetches HyperFrames 0.10.23 on first use, which may also download a headless Chrome. The composition loads GSAP 3.15.0 from jsDelivr, so rendering needs a network connection.

## Preview and render

From this folder (`marketing/demo-video`):

```sh
npm run dev      # preview in the browser
npm run check    # lint and checks
npm run render -- --output renders/video.mp4
./add-music.sh renders/video.mp4 renders/video-music.mp4
```

The render is silent; `add-music.sh` adds the sound. `renders/` is ignored by Git.

The check reports three warnings (empty first frame, no sound in the composition, a 3.5 second still section). The approved video has them too.

The typeface is the system font (SF Pro), so render on a Mac to get the same look.

## 4K

```sh
npm run render -- --resolution 4k --output renders/video-4k.mp4
./add-music.sh renders/video-4k.mp4 renders/video-4k-music.mp4
```

This draws the text and graphics at 3840x2160 but scales up the three screen recordings in `assets/`. The approved 4K files used larger recordings (2240x1260, 1600x1600 and 2336x1460) that are not in this repo, so a 4K render from here is softer in those scenes. The 4K command has not been test run.

## Music

Generated with ElevenLabs Music from the composition plan in `music/peel-good.json`; the result is `music/peel-good.mp3`. Generating again from the same plan will not give the same audio, so keep the MP3.

`music/glass.mp3` is the glass smash sound that plays over the music.

## Approved renders

The approved files are not in Git. They are on Davide's Mac in `~/Downloads/Approved videos/Peel Good Inc`:

| File | Bytes |
| --- | --- |
| `Peel Good Inc demo.mp4` | 9,599,439 |
| `Peel Good Inc demo (music).mp4` | 10,711,157 |
| `Peel Good Inc demo 4K.mp4` | 26,047,680 |
| `Peel Good Inc demo 4K (music).mp4` | 27,159,138 |
| `Peel Good Inc thumbnail 1280x720.jpg` | 135,808 |
| `Peel Good Inc thumbnail 2560x1440.png` | 1,662,331 |
| `web/demo.mp4` | 10,711,157 |
| `web/demo.jpg` | 249,122 |
| `web/demo.vtt` | 1,006 |
| `web/description.txt` | 577 |

The thumbnail source is not in this folder.

## Logos

The printer logos in `assets/logos/verified/` are trademarks of their owners and are not covered by this repository's MIT license. Rollo is set as plain text. Only add brands whose support has been verified; see the `PRINTER_BRANDS` list in `index.html`.
