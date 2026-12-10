# MCP demo animation

Source of `docs/images/mcp_demo.gif`, the animation shown in the MCP section
of the root and package READMEs.

It is an **illustrative** animation, not a screen recording: the app screens,
the agent's terminal and the tool output are drawn in `demo.html` and
simplified for readability (the real `get_riverpod_logs` output is compact
JSON). The tool names and the `claude mcp add` command in it are real.

## Editing

Everything is driven by `setT(t)` in `demo.html` (time in seconds), so any
frame can be opened and checked in a browser. The timeline lives in a few
tables at the top of its script:

- `CAM` — camera keyframes `[time, centerX, centerY, scale]`
- `TAPS` — tap indicators `[time, x, y]`
- `CAPS` — captions in the bottom band
- the `L` array in `term()` — terminal lines and when they appear

`window.setT` holds the frame at 12.6 s for one second so the callout is read
before the caption and the agent's answer arrive. If you change the total
length, update `DURATION` in `render.js`.

## Rendering

Needs Playwright (with Chromium) and ffmpeg.

```bash
node tool/mcp_demo/render.js docs/images
```

This writes `mcp_demo.gif` (README, 960×540, 15 fps) and `mcp_demo.mp4`
(1920×1080, 30 fps, for web pages). Commit only the GIF; keep it under
~5 MB so it loads quickly on GitHub and pub.dev.
