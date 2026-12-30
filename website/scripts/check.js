import assert from 'node:assert/strict';
import { existsSync, readFileSync } from 'node:fs';
import { pages } from './content.js';

const origin = 'https://metal-cast.tuanshuji.cn';
const read = file => readFileSync('dist/' + file, 'utf8');
const urls = [...read('sitemap.xml').matchAll(/<loc>([^<]+)<\/loc>/g)].map(m=>m[1]);
const unique = new Set(urls);
const titles = new Set();
const descriptions = new Set();
assert.equal(unique.size, Object.keys(pages).length * 2);
assert.equal(unique.size, urls.length);
assert(read('robots.txt').includes('Sitemap: '+origin+'/sitemap.xml'));
for (const url of urls) {
  assert(url.startsWith(origin+'/') && url.endsWith('/'), url);
  const path = url.slice(origin.length);
  const html = read(path.slice(1)+'index.html');
  const zh = path.replace(/^\/en\//,'/');
  const en = '/en'+zh;
  assert(html.includes('<html lang="'+(path===zh?'zh-CN':'en')+'"'),url);
  assert(html.includes('rel="canonical" href="'+url+'"'),url);
  assert.equal((html.match(/<h1\b/g)||[]).length,1,url);
  assert(!/noindex|%VERSION%|%NOTES%|localhost|127\.0\.0\.1/.test(html),url);
  for (const [lang,route] of [['zh-CN',zh],['en',en],['x-default',zh]]) {
    assert(html.includes('hreflang="'+lang+'" href="'+origin+route+'"'),url+' '+lang);
  }
  assert(html.includes('href="'+(path===zh?en:zh)+'"'),url);
  for (const [set,value] of [[titles,html.match(/<title>([^<]+)/)?.[1]],
      [descriptions,html.match(/name="description" content="([^"]+)/)?.[1]]]) {
    assert(value && !set.has(value),url+' duplicate or missing metadata');
    set.add(value);
  }
  for(const tag of ['og:title','og:url','og:image','twitter:card']) assert(html.includes('"'+tag+'"'),url);
  const graph = JSON.parse(html.match(/<script type="application\/ld\+json">([\s\S]+?)<\/script>/)[1]);
  assert(graph['@graph'].some(item=>item['@id']===url+'#page'),url);
  for (const [,ref] of html.matchAll(/\b(?:href|src|poster)="([^"]+)"/g)) {
    const target = new URL(ref,url);
    if(target.origin!==origin) continue;
    if(target.pathname.endsWith('/')) {
      assert(unique.has(origin+target.pathname),url+' → '+ref);
      if(target.hash) assert(read(target.pathname.slice(1)+'index.html').includes('id="'+target.hash.slice(1)+'"'),url+' → '+ref);
    } else assert(existsSync('dist'+target.pathname),url+' → '+ref);
  }
}
console.log('SEO checks passed for '+urls.length+' pages.');
