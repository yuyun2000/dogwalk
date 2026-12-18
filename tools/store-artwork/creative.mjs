#!/usr/bin/env node
import { readFile, writeFile, mkdir, readdir } from 'node:fs/promises';
import { resolve, dirname, join, relative } from 'node:path';
import { fileURLToPath } from 'node:url';
import { homedir } from 'node:os';
import { createRequire } from 'node:module';
import { createHash } from 'node:crypto';

const scriptDir = dirname(fileURLToPath(import.meta.url));
const root = resolve(scriptDir, '../..');
const require = createRequire(import.meta.url);
const runtime = createRequire(join(homedir(), '.cache/codex-runtimes/codex-primary-runtime/dependencies/node/.creative.cjs'));
function dependency(name) {
  try {
    require.resolve(name);
  } catch (error) {
    if (error.code !== 'MODULE_NOT_FOUND') throw error;
    return runtime(name);
  }
  return require(name);
}
const sharp = dependency('sharp');
const { chromium } = dependency('playwright');

const escape = s => String(s).replace(/[&<>"']/g, c => ({ '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;', "'": '&#39;' }[c]));
const hash = b => createHash('sha256').update(b).digest('hex');

const raw = resolve(process.argv[2] ?? join(root, '.build/store-assets/raw/iphone-63'));
const output = resolve(process.argv[3] ?? join(root, 'docs/store-assets/creative'));
const config = JSON.parse(await readFile(join(scriptDir, 'creative-assets.json'), 'utf8'));
const template = await readFile(join(scriptDir, 'creative-template.html'), 'utf8');

if (config.version !== 1 || !template.includes("connect-src 'none'") || /https?:\/\//.test(template)) {
  throw Error('配置或离线模板不合法');
}

const files = await readdir(raw);
const sources = new Map();
for (const asset of config.assets) {
  for (const screen of asset.screens) {
    if (sources.has(screen.prefix)) continue;
    const matches = files.filter(f => f.startsWith(`${screen.prefix}_`) && f.endsWith('.png'));
    if (matches.length !== 1) throw Error(`前缀 ${screen.prefix} 未匹配到唯一原图`);
    const path = join(raw, matches[0]);
    const buffer = await readFile(path);
    const info = await sharp(buffer).metadata();
    if (info.format !== 'png' || info.width !== 1206 || info.height !== 2622) {
      throw Error(`需要 1206×2622 原图，实际 ${info.width}×${info.height}`);
    }
    sources.set(screen.prefix, { path, buffer, info });
  }
}

await mkdir(output, { recursive: true });
await mkdir(join(output, 'review'), { recursive: true });

const browser = await chromium.launch({
  executablePath: '/Applications/Google Chrome.app/Contents/MacOS/Google Chrome',
  headless: true,
  args: ['--disable-background-networking', '--disable-component-update', '--disable-sync', '--no-first-run', '--host-resolver-rules=MAP * ~NOTFOUND'],
});

const manifest = [];
try {
  const context = await browser.newContext({ deviceScaleFactor: 1, locale: 'zh-CN', colorScheme: 'light', serviceWorkers: 'block' });
  let attempted = 0;
  await context.route('**/*', async route => { attempted++; await route.abort(); });
  await context.setOffline(true);
  const page = await context.newPage();

  for (const asset of config.assets) {
    const c = asset.copy;
    const [l, t, r, b] = asset.safe;
    const screens = asset.screens.map(s => {
      const source = sources.get(s.prefix);
      const h = s.width * source.info.height / source.info.width;
      return `<img class="screen foreground" src="data:image/png;base64,${source.buffer.toString('base64')}" alt="实际界面，示例资料" style="left:${s.x}px;top:${s.y}px;width:${s.width}px;height:${h}px">`;
    }).join('');
    const values = {
      TITLE: escape(asset.id),
      WIDTH: asset.width,
      HEIGHT: asset.height,
      ACCENT: asset.accent,
      COPY_X: c.x,
      COPY_Y: c.y,
      COPY_WIDTH: c.width,
      BRAND_SIZE: c.brandSize,
      TITLE_SIZE: c.titleSize,
      SUBTITLE_SIZE: c.subtitleSize,
      BRAND: escape(config.brand),
      HEADLINE: c.title.map(s => `<span>${escape(s)}</span>`).join(''),
      SUBTITLE: escape(c.subtitle),
      SCREENS: screens,
      EXAMPLE: escape(config.exampleLabel),
      LABEL_X: asset.label.x,
      LABEL_Y: asset.label.y,
      LABEL_SIZE: asset.label.size,
      SAFE_X: l,
      SAFE_Y: t,
      SAFE_WIDTH: r - l,
      SAFE_HEIGHT: b - t,
      GUIDE_DISPLAY: 'none',
    };
    const fill = () => template.replace(/\{\{([A-Z_]+)\}\}/g, (_, key) => {
      if (!(key in values)) throw Error(`未知模板参数：${key}`);
      return values[key];
    });
    await page.setViewportSize({ width: asset.width, height: asset.height });
    await page.setContent(fill(), { waitUntil: 'load' });
    await page.evaluate(() => document.fonts.ready);

    const boxes = await page.evaluate(() => [...document.querySelectorAll('.foreground')].map(el => {
      const q = el.getBoundingClientRect();
      return { left: Math.round(q.left), top: Math.round(q.top), right: Math.round(q.right), bottom: Math.round(q.bottom), overflow: el.scrollWidth > el.clientWidth + 1 };
    }));
    const bad = boxes.filter(q => q.left < l || q.top < t || q.right > r || q.bottom > b || q.overflow);
    if (bad.length > 0 || attempted > 0) {
      throw Error(`${asset.id} 超出安全区或发生网络请求: safe=${JSON.stringify(asset.safe)}, bad=${JSON.stringify(bad)}, attempted=${attempted}`);
    }

    const capture = await page.screenshot({ type: 'png' });
    const buffer = await sharp(capture).flatten({ background: '#ffffff' }).removeAlpha().toColourspace('srgb').png({ compressionLevel: 9 }).toBuffer();
    const info = await sharp(buffer).metadata();
    if (info.hasAlpha || info.channels !== 3 || info.width !== asset.width || info.height !== asset.height) {
      throw Error(`输出尺寸或通道错误: ${info.width}×${info.height} channels=${info.channels} alpha=${info.hasAlpha}`);
    }
    await writeFile(join(output, asset.file), buffer);
    const thumb = await sharp(buffer).resize({ width: 1440 }).removeAlpha().png().toBuffer();
    await writeFile(join(output, 'review', `${asset.id}-preview.png`), thumb);

    values.GUIDE_DISPLAY = 'block';
    await page.setContent(fill(), { waitUntil: 'load' });
    await page.evaluate(() => document.fonts.ready);
    await writeFile(join(output, 'review', `${asset.id}-safe-area.png`), await sharp(await page.screenshot()).resize({ width: 1440 }).removeAlpha().png().toBuffer());

    manifest.push({
      id: asset.id,
      file: asset.file,
      size: [info.width, info.height],
      channels: info.channels,
      hasAlpha: info.hasAlpha,
      sha256: hash(buffer),
      appleSafeArea: asset.safe,
      layout: boxes,
      sources: asset.screens.map(s => ({ file: relative(root, sources.get(s.prefix).path), sha256: hash(sources.get(s.prefix).buffer) })),
    });
    process.stdout.write(`✓ ${asset.file} (${info.width}×${info.height}, 8-bit RGB, safe-area OK)\n`);
  }
  await writeFile(join(output, 'manifest.json'), JSON.stringify({ generatedAt: new Date().toISOString(), appVersion: '1.0 (2)', assets: manifest }, null, 2) + '\n');
} finally {
  await browser.close();
}
