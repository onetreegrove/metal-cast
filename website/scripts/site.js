import { readFileSync } from 'node:fs';
import { pages } from './content.js';

const origin = 'https://metal-cast.tuanshuji.cn';
const repo = 'https://github.com/onetreegrove/metal-cast';
const read = name => readFileSync(new URL('../../' + name, import.meta.url), 'utf8');
const version = read('VERSION').trim();
const release = read('CHANGELOG.md').split(/^## /m).find(s => s.startsWith(version + ' - '));
if (!release || !/^\d+\.\d+\.\d+(-rc\.\d+)?$/.test(version)) throw Error('Check VERSION and CHANGELOG.md');
const date = release.split(/\r?\n/)[0].split(' - ')[1];
const notes = [...release.matchAll(/^- (.+)/gm)].slice(0,4).map(m=>m[1].split('。')[0]).join(' · ');
const assets = repo + '/releases/download/v' + version + '/';
const pkg = assets + 'MetalCast-' + version + '-macOS-Universal.';
const path = (key,en) => (en ? '/en/' : '/') + (key ? key + '/' : '');
const esc = s => s.replaceAll('&','&amp;').replaceAll('<','&lt;').replaceAll('"','&quot;');
const languages = ['zh-CN','en'];
const labels = {
  '':['首页','Home'], download:['下载','Download'],
  'guides/android-to-mac':['USB 投屏','USB setup'],
  'guides/wireless-debugging':['无线投屏','Wi-Fi pairing'],
  'guides/troubleshooting':['故障排查','Troubleshooting'],
  'features/multi-device':['多设备群控','Group control'],
  'features/screen-recording':['截图与录屏','Recording'],
  'features/keyboard-mouse':['键鼠映射','Key mapping'],
  'features/mumu':['MuMu 多开','MuMu profiles'],
  'compare/scrcpy':['对比 scrcpy','Compare scrcpy'],
  faq:['常见问题','FAQ'], privacy:['隐私与权限','Privacy'],
  changelog:['更新日志','Release notes'], about:['关于项目','About']
};
const keys = Object.keys(pages);
const highlights = {
  '1.0.1':'Reduces Android clipboard prompts, fixes an APK picker conflict and moves USB-to-Wi-Fi switching to the control center.',
  '1.0.0':'First stable release with USB and Wi-Fi mirroring, multiple windows, group control, silent MP4 recording and file transfers.'
};
const history = read('CHANGELOG.md').split(/^## /m).slice(1).map(entry=>{
  const [tag,day] = entry.split(/\r?\n/)[0].split(' - ');
  const summary = [...entry.split('### 下载')[0].matchAll(/^- (.+)/gm)].slice(0,3).map(m=>m[1].split('。')[0]).join('。');
  return {tag,day,summary};
});
function changelog(en) {
  return history.map(({tag,day,summary})=>`<h2><a href="${repo}/releases/tag/v${encodeURIComponent(tag)}">v${esc(tag)} ↗</a> · ${esc(day)}</h2><p>${esc(en ? highlights[tag] || 'Read the original release notes on GitHub.' : summary)}</p>`).join('');
}
const routes = keys.flatMap(key => [0,1].map(en => ({key,en,url:path(key,en)})));
const link = (key,en) => `<a href="${path(key,en)}">${labels[key][en]}</a>`;
const switcher = (key,en) => `<a class="locale" lang="${languages[1-en]}" hreflang="${languages[1-en]}" href="${path(key,1-en)}">${en?'中文':'English'}</a>`;

function metadata(key,en) {
  const [name,description] = pages[key][en];
  const title = key && !name.includes('MetalCast') ? name + ' | MetalCast' : name;
  const url = origin + path(key,en);
  const image = origin + '/stage.jpg';
  const graph = [
    {'@type':'WebSite','@id':origin+'/#site',url:origin+'/',name:'MetalCast',inLanguage:languages},
    {'@type':key.startsWith('guides/') || key.startsWith('features/') ? 'TechArticle':'WebPage',
      '@id':url+'#page',url,name,description,inLanguage:languages[en],isPartOf:{'@id':origin+'/#site'}}
  ];
  if (key) graph.push({'@type':'BreadcrumbList',itemListElement:['',key].map((k,i)=>({
    '@type':'ListItem',position:i+1,name:i?name:labels[''][en],item:origin+path(k,en)
  }))});
  if (!key || key==='download') graph.push({
    '@type':'SoftwareApplication',name:'MetalCast',url:origin+path('',en),operatingSystem:'macOS 13+',
    applicationCategory:'UtilitiesApplication',softwareVersion:version,downloadUrl:pkg+'dmg',
    image:origin+'/app-icon-512.png',license:repo+'/blob/main/LICENSE',sameAs:repo,
    offers:{'@type':'Offer',price:0,priceCurrency:'USD'}
  });
  if (!key || key==='features/screen-recording') graph.push({
    '@type':'VideoObject',name:en?'Find recording and window shortcuts in MetalCast':'在 MetalCast 中查找录屏与窗口快捷键',
    description:en?'Search for two actions in the Chinese preferences window.':'在偏好设置的快捷键页依次搜索录屏和窗口。',
    ...(process.env.VIDEO_UPLOAD_DATE ? {uploadDate:process.env.VIDEO_UPLOAD_DATE} : {}),duration:'PT11S',inLanguage:'zh-CN',
    thumbnailUrl:origin+'/demo/appearance.png',contentUrl:origin+'/demo/search.mp4'
  });
  return `<title>${esc(title)}</title>
<meta name="description" content="${esc(description)}">
<link rel="canonical" href="${url}">
${[...languages,'x-default'].map((lang,i)=>`<link rel="alternate" hreflang="${lang}" href="${origin+path(key,i===1)}">`).join('\n')}
${Object.entries({ 'og:title':title,'og:description':description,'og:url':url,'og:site_name':'MetalCast',
    'og:type':key==='download'||!key?'website':'article','og:image':image,'og:locale':en?'en_US':'zh_CN',
    'twitter:card':'summary_large_image','twitter:title':title,'twitter:description':description,'twitter:image':image
  }).map(([k,v])=>`<meta ${k.startsWith('og')?'property':'name'}="${k}" content="${esc(v)}">`).join('\n')}
<script type="application/ld+json">${JSON.stringify({'@context':'https://schema.org','@graph':graph}).replaceAll('<','\\u003c')}</script>`;
}

function directory(en) {
  return `<nav class="library container" id="guides" aria-label="${en?'Resources':'使用指南'}">
    <h2>${en?'Explore MetalCast':'使用指南与常见问题'}</h2>
    <div>${Object.keys(labels).slice(1).map(k=>link(k,en)).join('')}</div></nav>`;
}
function specs(en) {
  const rows = en ? [['Platform','macOS 13+ · Apple silicon / Intel'],['Connection','USB · Wi-Fi · MuMu'],['Video','VideoToolbox · Metal'],['License','Free · MIT']]
    : [['系统要求','macOS 13+ · Apple Silicon / Intel'],['连接方式','USB · Wi-Fi · MuMu 模拟器'],['视频处理','VideoToolbox 硬解 · Metal 渲染'],['授权方式','免费开源 · MIT']];
  return `<dl class="facts container">${rows.map(([a,b])=>`<div><dt>${a}</dt><dd>${b}</dd></div>`).join('')}</dl>`;
}
function demo(en) {
  return `<video class="film" controls playsinline muted preload="none" poster="/demo/appearance.png" src="/demo/search.mp4" width="974" height="626" aria-label="${en?'Shortcut search in Chinese':'快捷键查找实录'}"></video>
    <div class="resources"><a href="/demo/shortcuts.png">${en?'Shortcuts screenshot':'快捷键截图'}</a><a href="/demo/appearance.png">${en?'Appearance screenshot':'外观设置截图'}</a></div>`;
}
function englishHome() {
  return `<section class="intro container">
    <p class="eyebrow">FREE & OPEN SOURCE · macOS 13+</p>
    <h1>Control Android <span class="title-gradient">from your Mac</span></h1>
    <p>Mirror a phone over USB or Wi-Fi. Type with your Mac keyboard, move files and control multiple devices in separate windows.</p>
    <div class="resources"><a class="btn btn-primary btn-lg" href="/en/download/">Download MetalCast v${version}</a><a href="#demo">Watch the demo ↓</a></div>
    <img src="/stage.jpg" width="912" height="415" alt="Illustration of multiple Android windows in the MetalCast workspace">
  </section>${specs(1)}
  <section class="reading">
    <h2>One window per device</h2><p>Use the full workspace for apps, files and settings. Press ⌘] for compact mode or ⌘⇧F for a borderless view. ${link('features/multi-device',1)} lets one primary window send selected actions to others.</p>
    <h2>Connect your first phone</h2><p>Enable USB debugging, plug in a data cable and approve your Mac on the phone. Select the device from the menu bar. For Android 11 or later, try ${link('guides/wireless-debugging',1)} with a six-digit code.</p>
    <h2 id="demo">Find a shortcut in seconds</h2><p>This 11-second clip shows the Chinese interface. Search for recording (录屏) or window (窗口) in Preferences. Press ⌘⇧E to start or stop a silent MP4 recording.</p>${demo(1)}
    <h2>Native video on macOS</h2><p>VideoToolbox decodes H.265 or H.264 frames. Metal displays them without copying the pixel data through the CPU. Recording reuses the encoded stream.</p>
    <h2>Before installing</h2><p>MetalCast is locally signed and has not been notarized by Apple. <a href="/en/download/">Verify your download and follow the installation steps.</a></p>
  </section>`;
}
function article(key,en) {
  const [name,summary,...sections] = pages[key][en];
  const downloads = `<div class="resources"><a class="btn btn-primary btn-lg" href="${pkg}dmg">Universal DMG</a><a href="${pkg}zip">ZIP</a><a href="${assets}SHA256SUMS.txt">SHA256SUMS.txt</a></div>
    <p>v${version} · ${date} · <a href="${repo}/releases/tag/v${version}">${en?'Release notes':'版本说明'}</a> · <a href="${repo}/releases">${en?'All releases':'全部版本'}</a></p>`;
  return `<article class="reading">
    <nav>${link('',en)} / ${labels[key][en]}</nav>
    <h1>${esc(name)}</h1><p class="summary">${esc(summary)}</p>
    ${key==='download'?downloads:''}
    ${key==='changelog'?changelog(en):''}
    ${sections.map(([heading,body])=>`<h2>${esc(heading)}</h2><p>${esc(body)}</p>`).join('')}
    ${key==='features/screen-recording'?demo(en):''}
    ${key==='compare/scrcpy'?`<p><a href="https://github.com/Genymobile/scrcpy">scrcpy ↗</a> · <a href="${repo}">MetalCast ↗</a></p>`:''}
    <div class="resources">${link(key==='download'?'guides/android-to-mac':'download',en)} ${link(key==='guides/wireless-debugging'?'guides/android-to-mac':'guides/wireless-debugging',en)}</div>
  </article>`;
}
function documentFor({key,en},css) {
  return `<!doctype html><html lang="${languages[en]}"><head><meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<link rel="icon" href="/favicon.png"><link rel="stylesheet" href="${css}">
${metadata(key,en)}</head>
<body class="guide"><header class="site-header"><div class="header-inner container">
<a class="brand" href="${path('',en)}"><img src="/app-icon-512.png" alt="" width="30" height="30">MetalCast</a>
<nav><a href="#guides">${en?'Guides':'指南'}</a>${switcher(key,en)}${link('download',en)}</nav></div></header>
<main>${key?article(key,en):englishHome()}</main>${directory(en)}
<footer class="container">MetalCast · MIT · <a href="${repo}">GitHub</a> · <a href="${repo}/issues">${en?'Report an issue':'反馈问题'}</a></footer></body></html>`;
}

const files = {
  'robots.txt': 'User-agent: *\nAllow: /\n\nSitemap: '+origin+'/sitemap.xml\n',
  'sitemap.xml': '<?xml version="1.0" encoding="UTF-8"?>\n<urlset xmlns="http://www.sitemaps.org/schemas/sitemap/0.9">\n'+
    routes.map(({url})=>'<url><loc>'+origin+url+'</loc></url>').join('\n')+'\n</urlset>'
};
export const site = {
  name:'metalcast-static-site',
  enforce:'post',
  transformIndexHtml: {
    order:'pre',
    handler(html) {
      return html.replace('<!-- metadata -->',()=>metadata('',0))
        .replace('<!-- locale -->',switcher('',0))
        .replace('<!-- resources -->',specs(0)+directory(0))
        .replaceAll('%VERSION%',version).replaceAll('%DATE%',date).replace('%NOTES%',()=>esc(notes));
    }
  },
  configureServer(server) {
    server.middlewares.use((req,res,next)=>{
      const pathname = req.url.split('?')[0];
      const file = pathname.slice(1);
      if (Object.hasOwn(files,file)) {
        res.setHeader('Content-Type',file.endsWith('xml')?'application/xml':'text/plain');
        return res.end(files[file]);
      }
      const route = routes.find(r=>r.url!=='/' && (r.url===pathname || r.url+'index.html'===pathname));
      if (!route) return next();
      res.setHeader('Content-Type','text/html; charset=utf-8');
      res.end(documentFor(route,'/src/styles/main.css'));
    });
  },
  generateBundle(_,bundle) {
    const css = Object.keys(bundle).find(name=>name.endsWith('.css'));
    if (!css) throw Error('Missing site stylesheet');
    const emit = (fileName,source)=>this.emitFile({type:'asset',fileName,source});
    for (const route of routes.slice(1)) emit(route.url.slice(1)+'index.html',documentFor(route,'/'+css));
    for (const [name,source] of Object.entries(files)) emit(name,source);
  }
};
