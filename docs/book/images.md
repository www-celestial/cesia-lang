# Images

In this chapter you read photos and drawings, make them smaller, cut them, turn them, lay a text or a logo on them, and
write them in the formats of the web, without their place or their camera unless you say so. [std/image] does it on
[libvips](https://www.libvips.org), the library under sharp and imgproxy, in a process of its own that a damaged or
hostile file can't leave: your program never decodes a byte of an image itself.

![A lake at sunset, drawn pixel by pixel by std/image](images/images-scene.jpg)

Every figure of this chapter is drawn by std/image, from the code beside it.

## Reading an image

[image.Type] tells the format of a file from its first bytes, never from its name: a file called `photo.png` that holds
an SVG drawing is an SVG.

```cesia
use std/image
use std/result
use std/text
logo = image.Encode("png", image.New(64, 64, "#3366cc"))!
image.Type(logo) --> "png"
image.Type("<html><body>hello</body></html>") --> missing
```

[image.Read] takes the bytes of a file, [image.Open] a path (it needs the permission to read it). Both give an `Ok` of an
image, or an `Err` with `Code` `"format"` for bytes that are no image std/image reads. Nothing is decoded yet: an image
is a list of steps, run all at once when you ask for a result.

```cesia
img = image.Read(logo)!
image.Info(img)! then [it.Width, it.Height, it.Format, it.Alpha] --> [64, 64, "png", false]
```

| Format | Read | Write | Notes |
| --- | --- | --- | --- |
| JPEG | yes | yes | progressive with `progressive = true`; no alpha: a clear image is laid on `background` |
| PNG | yes | yes | a `quality` makes a PNG of a palette, as pngquant does |
| WebP | yes | yes | lossy, lossless, animated |
| AVIF | yes | yes | AV1 in HEIF: the smallest files of the web, the slowest to write |
| JPEG XL | yes | yes | lossless recompression of a JPEG, lossy, lossless |
| GIF | yes | yes | animated; its palette made by libimagequant |
| TIFF | yes | yes | its pages are the frames of an animation |
| HEIC | yes | no | HEVC, the codec of HEIC, is covered by patents whose licences a free program can't grant: write AVIF instead |
| SVG | yes | no | drawn by librsvg at `dpi`, in the worker, with no script, no file and no network |

## Steps

A step gives a new image; nothing runs yet. Steps chain with `then`, which passes the image as the step's next argument.

### Resize

[image.Resize] takes a width, a height, or both, and keeps the proportions. `fit` says how an image takes both, as CSS's
`object-fit`:

```cesia
photo = image.New(1600, 1200)
image.Info(image.Resize(photo, width = 400))! then [it.Width, it.Height] --> [400, 300]
image.Info(image.Resize(photo, width = 200, height = 200, fit = "cover"))! then [it.Width, it.Height] --> [200, 200]
image.Info(image.Resize(photo, width = 4000))!.Width --> 1600
```

![The four fits of Resize at 200 by 200 pixels](images/images-fits.png)

- `"inside"`, the default: within both; the image may be smaller on one side.
- `"cover"`: fills both and cuts what passes, at `position`.
- `"contain"`: within both, on `background` (clear by default).
- `"fill"`: stretched to both, the proportions lost.

An image is never made larger unless `enlarge = true`. The filter is Lanczos 3 by default, the sharpest; `kernel` takes
`"nearest"`, `"linear"`, `"cubic"`, `"mitchell"`, `"lanczos2"` and `"lanczos3"`.

A resize as the first step asks the decoder for a smaller image: JPEG decodes at 1/2, 1/4 or 1/8 of its size directly,
WebP and HEIF likewise. A photo of 24 megapixels made 400 pixels wide decodes about an eighth of its pixels; this is
*shrink-on-load*, and it is why a thumbnail costs milliseconds, not the time of the whole photo.

### Crops

[image.Crop] cuts a rectangle, counted in pixels from the top left, from 0. [image.SmartCrop] and `Resize` with `fit =
"cover"` choose what to keep: `position = "attention"` keeps what a person looks at first (skin, saturated colours,
edges), `"entropy"` the busiest part, and `"center"`, `"top"`, `"bottom-right"` and the other sides and corners keep that
part.

```cesia
image.Info(image.Crop(100, 50, 320, 240, photo))! then [it.Width, it.Height] --> [320, 240]
image.Info(image.SmartCrop(300, 300, photo))! then [it.Width, it.Height] --> [300, 300]
```

![Cover at the center, by attention and by entropy](images/images-crops.png)

### Turning, flipping, colours

[image.Rotate] turns by any angle, a multiple of 90 without loss; [image.Flip] mirrors, `"horizontal"` or `"vertical"`;
[image.Gray] keeps the light only; [image.Srgb] brings an image in another colour space (CMYK, a wide gamut, a profile of
a camera) to sRGB, the colours of the web; [image.Sharpen] and [image.Blur] take a sigma, in pixels.

```cesia
image.Info(image.Rotate(90, photo))! then [it.Width, it.Height] --> [1200, 1600]
image.Info(image.Gray(photo))!.Bands --> 1
```

The orientation that a phone writes in a photo's Exif is always applied as the photo is read: a portrait taken sideways
comes out upright, and its Exif says orientation 1 after.

### Compose, text, watermarks

[image.Compose] lays an image over another, at `left` and `top`, or at a `position` with a `margin`, with an `opacity`, a
blend `mode` (`"over"`, `"multiply"`, `"screen"`, `"overlay"` and the others of PDF), or repeated as tiles. [image.Text]
draws words with Pango and the fonts of the machine, Pango's markup included.

```cesia
mark = image.Text("© Celestial 2026", font = "sans bold 20", color = "#ffffffcc")
marked = image.Compose(mark, photo, position = "bottom-right", margin = 14)
image.Info(marked)!.Width --> 1600
```

![A watermark at the bottom right](images/images-watermark.jpg)

### Pixels you compute

[image.New] makes a canvas of one colour; [image.FromPixels] makes an image of bytes that a program computed, a byte for
each band of each pixel, row by row; [image.Pixels] gives them back.

```cesia
red = {Width: 2, Height: 1, Bands: 3, Bytes: text.FromBytes([255, 0, 0, 255, 0, 0])}
image.Pixels(image.FromPixels(red))! == red --> true
```

### Animations

[image.Read] with `animated = true` keeps every frame of a GIF, a WebP, an AVIF or a TIFF of several pages;
[image.Frames] keeps some; [image.Animate] makes one of images of one size. GIF and WebP write them as animations.

```cesia
small = image.New(240, 150, "#202040")
dusk = image.Animate([small, image.Gray(small)], delay = 250)
image.Info(dusk)! then [it.Frames, it.Delays] --> [2, [250, 250]]
```

![Eight frames of the evening, a WebP animation](images/images-dusk.webp)

## Writing

[image.Encode] gives the bytes of a file; [image.Save] writes one, its format from its extension. `quality` goes from 1
to 100; `effort` from 1 (fastest) to 10 (smallest file), on every format, mapped to each encoder's own scale; `lossless`
for WebP, AVIF and JPEG XL.

```cesia
image.Encode("webp", photo, quality = 80) then result.MapOk(image.Type) --> result.Ok("webp")
image.Encode("avif", photo, quality = 50, effort = 4) then result.MapOk(image.Type) --> result.Ok("avif")
image.Encode("heic", photo) then result.MapErr(it.Code) --> result.Err("format")
```

## Metadata

A file keeps only its colour profile unless you name what else stays: `keep` lists `"profile"` (the default), `"exif"`,
`"xmp"`, `"iptc"` and `"gps"`. A photo straight from a phone holds where it was taken, to a few metres, and the model of
the phone; written by std/image, it holds neither. Even with `"exif"` or `"xmp"` kept, the position goes, unless
`"gps"` is kept too. [image.Metadata] reads them all.

```cesia
plain = image.Read(image.Encode("jpeg", photo)!)!
image.Metadata(plain)! then [it.Gps, it.Xmp] --> [missing, missing]
```

## Placeholders

A page shows something while a photo loads: a *placeholder*. [image.BlurHash] gives the [BlurHash](https://blurha.sh) of
an image, about 28 characters that a page draws as a blur of its colours; a placeholder can also be the image itself, 16
pixels wide, written as a WebP of about 90 bytes, which the page shows large and blurred (LQIP, a low-quality image
placeholder).

```cesia
text.ByteLength(image.BlurHash(photo)!) --> 28
```

![A placeholder of 16 pixels made large, beside the photo](images/images-placeholder.png)

Centauri's uploads keep both, as a setting; BlurHash by default (see its chapter on files).

## Limits

Each image has limits, checked before a pixel is decoded or made, from the size the file declares:

- `pixels`, the most pixels of an image, frames counted: 100,000,000 by default. A PNG of 70 bytes that claims
  100,000 x 100,000 pixels, a *decompression bomb*, stops there with an `Err` of `Code` `"pixels"`; so do `New`,
  `Resize` with `enlarge`, `Compose` and `Animate` past it.
- `frames`, the most frames of an animation: 1,000 (`Code` `"frames"`).
- `seconds`, the most time the program of one image may take: 30 by default. Past it, its worker is stopped and the next
  image gets a new one (`Code` `"time"`).
- `memory`, the most memory a worker may take: 2 GiB by default. Past it, the image fails, never your program.

[image.Setup] sets them for every image, with the number of workers and their threads; `Read` sets `pixels`, `frames`
and `seconds` for one. [image.Stats] tells the workers.

```cesia
image.Setup(seconds = 10, pixels = 50000000) --> result.Ok(missing)
image.Stats().Sandbox --> "seccomp+landlock"
image.Setup(seconds = 30, pixels = 100000000) --> result.Ok(missing)
```

## The worker and its walls

Image decoders are large programs in C that read files from strangers: they are where browsers and phones found most of
their security flaws (the WebP flaw of 2023, CVE-2023-4863, ran code on any phone that showed an image). std/image never
decodes in your program's process. The first image starts `cesia image-worker`, a process of the same binary, which loads
libvips, readies its codecs and fonts, then raises its walls before it reads a byte:

![Your program, the shared memory and the walled worker](images/images-worker.svg)

On Linux:

- *seccomp*, a filter of the system calls in the kernel: the worker may compute, take memory and start threads; it can't
  open a socket, run a program, start a process, send a signal out, map memory that executes, or write anywhere but its
  answers. A call that only an attack makes (`execve`, `socket`, `ptrace` and 50 more) kills it at once.
- *Landlock*, the file walls of Linux 5.13 and later: of every file, it reads only the fonts.
- limits of the kernel: its memory, the shared memory it may grow, no core dump (a dump would hold someone's photo), a
  few descriptors; no new privileges; no other process of yours may read its memory.

On macOS:

- *Seatbelt*, the sandbox of macOS, which its own services run in: a profile that denies every operation but reading the
  fonts; no other file, no network, no program, no process, no signal out, no service of the system.
- limits of the kernel: its address space grows by the memory allowed at most, no core dump, a few descriptors. The
  shared memory keeps the size it was made with: macOS lets no one change it. No other process of yours may read its
  memory, a right macOS gives only to debuggers.

The bytes go in and out through shared memory, one copy each way; the program goes through a pipe. A worker that
crashes, takes too long or breaks a wall gives an `Err` (`"crash"`, `"time"`), and the next image a new worker: your
program goes on. Half the cores (at most 4) run workers at once; a fiber that asks for an image while all work waits,
and the other fibers go on.

What is tried, each time the tests run: the bombs above, a GIF of 1,500 frames, polyglots (a JPEG followed by a page with a
script and a zip archive; a GIF that is also JavaScript: written again, nothing after the image remains), an SVG with a
script, images of `file://` and `http://`, an entity of `/etc/passwd` and the *billion laughs* of entities in entities,
the place in Exif and in XMP, an orientation no camera writes, a program past its seconds; and, in a process put behind
the same walls, 18 calls a taken-over decoder would make, from `socket` and `execve` to a `stat` of `/etc/shadow`.
200,000 files of the nine formats, changed, cut, repeated and widened at random, went through the worker: every answer was
an `Ok` or a known `Err`, and no worker crashed.

std/image runs on Linux (x86-64 and arm64) and on macOS, whose walls are above. On Windows, which has neither, each image
is an `Err` of `Code` `"library"` that says so. A release of Cesia holds libvips 8.18 in its `lib/`, with its codecs,
fonts and colour inside it, as sharp builds it: every format above but JPEG XL, and HEIC, whose HEVC it leaves out for
its patents; each is an `Err` of `Code` `"format"` that says so. Built from the sources, Cesia takes the system's
libvips, 8.15 or later (`libvips` on Arch, Fedora and Homebrew, `libvips42` on Debian and Ubuntu 24.04), with the
codecs the system built it with: an older one is an `Err` that names its version. `Stats`
tells the walls a worker runs in: `"seccomp+landlock"`, `"seccomp"` on a Linux older than 5.13, `"seatbelt"` on macOS.

## Speed

A thumbnail of a photo of 12 megapixels (4,032 x 3,024, as a phone takes them), 400 pixels on its longest side, written
as a JPEG of quality 75: [see the measures](#measures). What std/image adds to libvips is the start of its worker, the
trip to the worker and back, one copy of the bytes each way and the program's words; the decoding and the encoding are
libvips' own. Its workers run side by side: with fibers, four photos are made at once.

### Measures

| | libvips' commands, `vips` and `vipsthumbnail` | std/image |
| --- | --- | --- |
| one photo, a process of its own (`vips thumbnail`, `cesia run`) | 146 ms, 20.5 MiB | 138 ms, 24.8 MiB |
| 40 photos in one process, 4 threads | 47.7 ms a photo, 35.7 MiB | 52.2 ms a photo, 40.4 MiB |
| the same, both writing optimised Huffman tables | 50.2 ms a photo | 51.8 ms a photo |
| 40 photos, 4 workers of a thread, by fibers | 48.9 ms a photo (its one process) | 18.9 ms a photo, 158 MiB |

std/image writes its JPEGs with optimised Huffman tables, as sharp does by default: these thumbnails are 28 % smaller,
3.6 KB rather than 5.0 KB, for about 3 ms more each. With the same setting, libvips' command and std/image take the same
time (Mann-Whitney p = 0.11 on the time, 0.82 on the processor's time). A worker starts in 66 ms, of which libvips' own
start takes 40, and holds about 40 MiB with libvips and its codecs.

The numbers are those of the job that wrote std/image, on the machine of the project, pinned to four of its eight cores,
median of 11 runs each, the two sides alternated, while the load went from 2.7 to 4.8; [Speed](speed.md) tells how Cesia
measures.
