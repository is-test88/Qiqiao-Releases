import assert from 'node:assert/strict'
import {execFileSync} from 'node:child_process'
import {createHash} from 'node:crypto'
import {copyFileSync, existsSync, mkdirSync, mkdtempSync, readdirSync, readFileSync, rmSync, writeFileSync} from 'node:fs'
import {tmpdir} from 'node:os'
import {join} from 'node:path'
import {test} from 'node:test'
import {fileURLToPath} from 'node:url'
import {stageUpdates} from './stage-updates.mjs'
import {verifyReadme, verifyWebsite} from './brand.mjs'

test('a single feature cannot replace the approved homepage, share card or README', () => {
  const page = readFileSync(new URL('index.html', import.meta.url), 'utf8')
  const readme = readFileSync(new URL('../README.md', import.meta.url), 'utf8')
  const assets = readme.includes('(Assets/seven-tools.png)') ? 'Assets' : 'assets'
  const cover = readFileSync(new URL('../' + assets + '/seven-tools.png', import.meta.url))
  verifyWebsite(page, cover)
  verifyReadme(readme)
  assert.throws(() => verifyWebsite(page.replace(/<h1>.*?<\/h1>/, '<h1>连续截图</h1>'), cover), /首屏/)
  assert.throws(() => verifyWebsite(page.replace('搜剪贴板、', ''), cover), /首屏/)
  assert.throws(() => verifyWebsite(page.replace('og:title', 'other:title'), cover), /分享标题/)
  assert.throws(() => verifyWebsite(page, Buffer.from('another cover')), /分享图/)
  assert.throws(() => verifyReadme(readme.replace(/^# .+$/m, '# 连续截图')), /README 标题/)
  assert.throws(() => verifyReadme(readme.replace('## 暂存架', '')), /七件工具/)
})

function fixture(t) {
  const root = mkdtempSync(join(tmpdir(), 'qiqiao-site-'))
  t.after(() => rmSync(root, {recursive: true, force: true}))
  const input = join(root, 'site/updates'), output = join(root, 'output')
  function put(build, name, content) {
    mkdirSync(join(input, String(build)), {recursive: true})
    writeFileSync(join(input, String(build), name), content)
  }
  const current = {tag_name: 'v1.0.8+349', draft: false, prerelease: false, body: '七巧 1.0.8', assets: []}
  put(349, 'release.txt', current.body)
  let html = '<a href="/updates/349/release.txt">Notes</a>'
  for (const extension of ['zip', 'dmg']) {
    const name = 'Qiqiao-1.0.8-universal.' + extension
    const data = Buffer.from(name)
    const digest = createHash('sha256').update(data).digest('hex')
    html += '<code>' + digest + '</code><button data-copy-verify="' + name + '" data-sha="' + digest + '"></button>'
    put(349, name, data)
    put(349, name + '.sha256', digest + '  ' + name + '\n')
    if (extension === 'zip') current.assets.push({name, size: data.length, digest: 'sha256:' + digest})
  }
  return {root, put, current, input, output, html, stage: (page = html) => stageUpdates(input, output, current, page)}
}

test('rendered download links and verification controls agree with the package in both modes', t => {
  // Small independent build inputs exercise the template without accessing production downloads.
  const {root} = fixture(t)
  const site = join(root, 'site')
  for (const dir of ['assets', 'Store', 'website']) mkdirSync(join(root, dir))
  for (const name of ['README.md', 'LICENSE', 'Qiqiao.mp4', 'Qiqiao-720p.mp4', '安装说明.pdf',
    'Store/Privacy.txt', 'Store/QiqiaoTitle-OFL.txt', 'Store/QiqiaoTitle.otf']) writeFileSync(join(root, name), '')
  writeFileSync(join(root, 'Store/Info.plist'),
    '<key>CFBundleVersion</key><string>349</string><key>CFBundleShortVersionString</key><string>1.0.8</string>')
  for (const name of ['index.html', 'style.css', 'site.js', '_headers', '_redirects']) {
    copyFileSync(new URL(name, import.meta.url), join(root, 'website', name))
  }
  const build = fileURLToPath(new URL('build.mjs', import.meta.url))
  for (const standalone of [false, true]) {
    execFileSync(process.execPath, [build, site, ...(standalone ? ['--standalone'] : [])], {cwd: root})
    const html = readFileSync(join(site, 'index.html'), 'utf8')
    const links = [...html.matchAll(/<a\b[^>]*\bdata-dl="(dmg|zip)"[^>]*>/g)]
    assert.equal(links.length, standalone ? 3 : 5)
    for (const ext of ['dmg', 'zip']) {
      const file = 'Qiqiao-1.0.8-universal.' + ext
      const local = '/updates/349/' + file
      const mirror = 'https://gitee.com/fantasy0114/Qiqiao-Releases/releases/download/v1.0.8-349/' + file
      const targets = links.filter(([, format]) => format === ext).map(([a]) => a.match(/href="([^"]+)"/)[1])
      assert.equal(targets[0], standalone ? local : mirror)
      assert.deepEqual(new Set(targets), new Set(standalone ? [local] : [local, mirror]))
      const controls = html.split('data-copy-verify="' + file + '"')
      assert.equal(controls.length, 3, 'download section and installation drawer both need ' + file)
    }
    const ids = [...html.matchAll(/\bid="([^"]+)"/g)].map(([, id]) => id)
    assert.equal(new Set(ids).size, ids.length)
    for (const [, id] of html.matchAll(/(?:href="#|aria-controls="|aria-labelledby=")([^"]+)"/g)) {
      assert(ids.includes(id), 'missing target ' + id)
    }
    // Keep each feature's own text as its accessible name. A repeated shortcut
    // hint on the anchors can mask every name in macOS accessibility clients.
    const tabs = [...html.matchAll(/<a\b([^>]*\bdata-select="\d+"[^>]*)>(.*?)<\/a>/gs)]
    assert.deepEqual(tabs.map(([, , body]) => body.replace(/<[^>]*>/g, '').trim()),
      ['截图取色', '暂存架', '窗口切换', '剪贴板', '菜单栏', '鼠标增强', '保持唤醒'])
    for (const [, attrs, body] of tabs) {
      assert.doesNotMatch(attrs, /\b(?:title|aria-label)=/)
      if (body.includes('<svg')) assert.match(body, /<svg\b[^>]*aria-hidden="true"/)
    }
  }
})

test('a fresh release needs only the current package and no release inventory', t => {
  const {stage, output} = fixture(t)
  stage()
  assert.deepEqual(readdirSync(output), ['349'])
  assert.equal(readdirSync(join(output, '349')).length, 5)
})

test('carry available files only, collapse rebuilds and preserve old notes', t => {
  const {put, stage, output} = fixture(t)
  for (const [version, build] of [['1.0.5', 342], ['1.0.6', 343], ['1.0.7', 347], ['1.0.7', 348]]) {
    put(build, 'release.txt', String(build))
    put(build, 'Qiqiao-' + version + '-universal.dmg', 'no historical checksum')
  }
  put(348, 'private.txt', 'do not publish')
  put(350, 'Qiqiao-1.0.9-universal.zip', 'future')
  stage()
  assert.deepEqual(readdirSync(join(output, '342')), ['release.txt'])
  assert.deepEqual(readdirSync(join(output, '347')), ['release.txt'])
  assert.deepEqual(readdirSync(join(output, '348')).sort(), ['Qiqiao-1.0.7-universal.dmg', 'release.txt'])
  assert.equal(readFileSync(join(output, '343/Qiqiao-1.0.6-universal.dmg'), 'utf8'), 'no historical checksum')
  assert(!readdirSync(output).includes('350'))
})

test('reject corrupted current files or mismatch with the signed release', t => {
  const a = fixture(t)
  a.put(349, 'Qiqiao-1.0.8-universal.dmg', 'corrupted')
  assert.throws(a.stage, /universal.dmg/)
  assert(!existsSync(a.output))
  const b = fixture(t)
  b.current.assets[0].digest = 'sha256:' + '0'.repeat(64)
  assert.throws(b.stage, assert.AssertionError)
  assert(!existsSync(b.output))
})

test('missing, blank and divergent release notes fail before either download is staged', t => {
  const {input, output, put, stage} = fixture(t)
  rmSync(join(input, '349/release.txt'))
  assert.throws(stage, /release\.txt/)
  put(349, 'release.txt', '  \n')
  assert.throws(stage, /Empty release\.txt/)
  put(349, 'release.txt', 'obsolete')
  assert.throws(stage, /Signed release notes differ/)
  assert(!existsSync(output))
})

test('repacking the same build cannot leave a stale visible hash or copy command', t => {
  const {html, stage, output} = fixture(t)
  assert.throws(() => stage(html.replace('/349/', '/348/')), /Website build/)
  assert.throws(() => stage(html.replace('<code>', '<code>stale')), /download hash/)
  const staleDialog = '<button data-copy-verify="Qiqiao-1.0.8-universal.dmg" data-sha="old"></button>'
  assert.throws(() => stage(html + staleDialog), /Verification command/)
  assert(!existsSync(output))
})
