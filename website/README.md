# 七巧官网

官网使用独立的 HTML、CSS、JavaScript 和 SVG，功能文案及演示素材映射在 build.mjs。只从公开发行仓库构建。无需安装依赖。

## 发行与下载

官网提供 DMG 和 ZIP。自动更新需要 ZIP，签名清单中的摘要必须和各下载线路的 ZIP 一致。源码从 GitHub 或 Gitee 仓库获取。

1. 在输出目录的 `updates/构建号/` 下放置正式 DMG、ZIP、对应的两份 `.sha256` 和 `release.txt`。单独准备签名更新清单。
2. 核对两个仓库的正式发行标签指向同一提交。GitHub 使用 `v版本号+构建号`，Gitee 使用 `v版本号-构建号`。上传四份文件并回读校验。
3. 从公开仓库根目录执行 `node website/build.mjs "$SITE_OUTPUT"`。如果国内镜像暂不可用，追加 `--standalone`，仅显示官网线路。
4. 执行 `node website/cloudflare.mjs "$SITE_OUTPUT" "$SIGNED_FEED" "$PAGES_OUTPUT" https://qiqiao-azx.pages.dev`。核对历史版本的更新说明和备用线路，再部署输出目录。上线后检查下载、签名、反馈入口及应用内更新。

两个仓库的手工安装附件只保留最近五个正式版本。发布验证通过后再轮换，保留标签、发行说明和宣传素材，预发布版本不参与轮换。
