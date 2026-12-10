// Renders tool/mcp_demo/demo.html into the README GIF (and an MP4 for web
// pages). See tool/mcp_demo/README.md.
//
// Usage (from the repository root):
//   node tool/mcp_demo/render.js [outDir]
// Needs Playwright (with Chromium) and ffmpeg on the PATH.
const {chromium} = require('playwright');
const {execFileSync} = require('child_process');
const fs = require('fs');
const os = require('os');
const path = require('path');

const FPS = 30;
const DURATION = 25; // seconds; keep in step with the timeline in demo.html
const SCALE = 1.6; // 1200x675 page -> 1920x1080 frames

(async () => {
  const outDir = path.resolve(process.argv[2] || 'docs/images');
  const frames = fs.mkdtempSync(path.join(os.tmpdir(), 'mcp_demo_'));
  const browser = await chromium.launch();
  const page = await browser.newPage({
    viewport: {width: 1200, height: 675},
    deviceScaleFactor: SCALE,
  });
  await page.goto('file://' + path.join(__dirname, 'demo.html'));
  await page.evaluate(() => document.fonts.ready);
  for (let i = 0; i < FPS * DURATION; i++) {
    await page.evaluate((t) => setT(t), i / FPS);
    await page.screenshot({
      path: path.join(frames, `f${String(i).padStart(4, '0')}.png`),
    });
  }
  await browser.close();

  const input = ['-framerate', String(FPS), '-i', path.join(frames, 'f%04d.png')];
  const ff = (args) => execFileSync('ffmpeg', ['-loglevel', 'error', '-y', ...args]);
  // MP4 for web pages (not committed).
  ff([...input, '-c:v', 'libx264', '-pix_fmt', 'yuv420p', '-crf', '18',
    '-preset', 'slow', '-movflags', '+faststart', path.join(outDir, 'mcp_demo.mp4')]);
  // GIF for the READMEs: 960 wide, 15 fps, kept under ~5 MB.
  const palette = path.join(frames, 'palette.png');
  ff([...input, '-vf',
    'fps=15,scale=960:-1:flags=lanczos,palettegen=stats_mode=diff:max_colors=160', palette]);
  ff([...input, '-i', palette, '-lavfi',
    'fps=15,scale=960:-1:flags=lanczos[x];[x][1:v]paletteuse=dither=bayer:bayer_scale=4:diff_mode=rectangle',
    '-loop', '0', path.join(outDir, 'mcp_demo.gif')]);
  fs.rmSync(frames, {recursive: true, force: true});
  console.log(`Wrote mcp_demo.gif and mcp_demo.mp4 to ${outDir}`);
})();
