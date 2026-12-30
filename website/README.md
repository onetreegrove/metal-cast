# MetalCast 静态官网

生产域名为 https://metal-cast.tuanshuji.cn ，中文首页为 /，英文首页为 /en/。在仓库的 website 目录运行以下命令，构建时需要上级目录的 VERSION 和 CHANGELOG.md。

```sh
pnpm install --frozen-lockfile
pnpm dev
pnpm build
pnpm preview
```

构建会执行 scripts/check.js。可用 pnpm check 单独复查 dist 中的页面标题、语言链接、canonical、结构化数据、站点地图及内部链接。开发时修改 VERSION 或 CHANGELOG.md 后重启开发服务器。

## 内容维护

- 中文交互首页使用 index.html，英文首页和共用组件在 scripts/site.js。scripts/content.js 按主题保存中英文正文。新增路径时同步添加 labels 中的中英文导航文字。
- 下载文件名和版本日期来自仓库。发布前检查对应 GitHub Release 已上传 DMG、ZIP 和 SHA256SUMS.txt。英文更新摘要由 highlights 维护，缺少译文时链接到原始发布说明。
- 录屏来自 MetalCast 1.0.1 中文界面。首次公开后可将实际首次上传时间以含时区的 ISO 8601 时间传入 VIDEO_UPLOAD_DATE 构建变量，写入 VideoObject。之后保留原日期。

## 发布和收录

1. 将 dist 内的文件发布到 HTTPS 域名根目录。开启目录 index.html，使用带尾斜杠的 URL。未知地址应返回 404。不要把所有地址改写到中文首页。
2. 统一 HTTP 和备用域名到上述 HTTPS 地址，保留路径。为带哈希的 assets 启用长期缓存，HTML、robots.txt、sitemap.xml 使用重新验证或短缓存。确保 CDN 允许公开页面、图像和视频被搜索爬虫访问。
3. 检查 /、/en/、/download/、/en/download/、/robots.txt 和 /sitemap.xml。确认无 X-Robots-Tag: noindex。检查 Google 和 Bing 的 URL 检查结果及实际渲染。
4. 在 Google Search Console 和 Bing Webmaster Tools 验证域名并提交 https://metal-cast.tuanshuji.cn/sitemap.xml 。上线后再设置 GitHub Homepage 和 README 官网入口，避免用户点到尚未发布的域名。
5. 分语言观察自然搜索点击、展示和下载页访问，使用 Bing AI Performance 跟踪引用。站点默认不加载第三方统计脚本。
