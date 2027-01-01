# Speed on the Mac

Goal: every control answers at once, like in a desktop RAW editor, without changing the finished picture.

**What was slow.** No CPU limit was found, and the film is computed on the GPU. But the iPhone's pauses were still
there: the preview waited 55 ms (RAW settings 120 ms) for a slider to rest, so nothing changed while it moved.

**What changed (Mac only, iPhone timing is untouched)**
- `LivePreview`: one picture is always being rendered and the newest settings come next.
- A full-size preview that takes longer than 45 ms gets a 1280 px draft while the setting moves. The full-size
  picture follows about 0.1 s after the last change.
- `MetalEngine+FilmCache`: the developed film is kept and reused while only print or scanner settings change. It is
  dropped with the other caches, for example before an export.
- `PhotoPreloader`: the photos before and after the open one are decoded in the background (one of them on an 8 GB
  Mac), and only while nothing is being edited.
- Shared: the DNG profile, saturation and vibrance pass uses all cores. Its result is the same.

**Checks**
- `DevelopedFilmCacheTests`: pictures from the kept film equal pictures from scratch, value for value.
- Smoke test: after dragging, the preview has its full size and the same pixels as a render from scratch; a photo
  opened ahead looks the same and keeps its edit.
- `SOLBE --smoke-test <folder> --perf` measures pictures per second while a setting moves, with the photos in
  `<folder>/Input`. `ios/Scripts/make_test_dng.py` writes a 24 MP test RAW. Build it with optimisation.
