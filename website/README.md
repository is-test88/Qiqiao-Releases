# 七巧官网

官网使用独立的 HTML、CSS、JavaScript 和 SVG，功能文案及演示素材映射在 build.mjs。只从公开发行仓库构建。需要 Node.js，无需安装 npm 依赖。

## 发行与下载

官网提供 DMG 和 ZIP。自动更新需要 ZIP，签名清单中的摘要必须和各下载线路的 ZIP 一致。源码从 GitHub 或 Gitee 仓库获取。

1. 每次只准备本次发行的文件。在 `$SITE_OUTPUT/updates/构建号/` 下放置正式 DMG、ZIP、对应的两份 `.sha256` 和 `release.txt`。将签名所用的 `release.md` 原样复制为 `release.txt`，包括末尾换行。可复用上次官网输出目录。签名清单用新的临时目录单独准备，旧站目录保留 335 过渡包。
2. 核对当次发行的两个仓库标签指向同一提交。GitHub 使用 `v版本号+构建号`，Gitee 使用 `v版本号-构建号`。上传四份文件并回读校验。
3. 从公开仓库根目录执行 `node website/build.mjs "$SITE_OUTPUT"`。如果国内镜像暂不可用，追加 `--standalone`，仅显示官网线路。
4. 执行 `node website/cloudflare.mjs "$SITE_OUTPUT" "$SIGNED_FEED" "$PAGES_OUTPUT" https://qiqiao-azx.pages.dev`。`$PAGES_OUTPUT` 必须是新目录。脚本只校验本次安装包、签名清单和更新说明。检查通过后部署输出目录，回读本次下载、反馈入口和应用内更新。

## 保留范围

GitHub、Gitee 和官网共用 `release-policy.mjs`。各处按版本号的数值降序最多保留三个不同的正式版本号，同一个版本号只留构建号最大的一套 DMG、ZIP 和两份校验文件。草稿和预发布不参与选择或清理。

只清理超出范围的安装附件，保留源码标签、发行记录、官网原有的 `release.txt` 和演示素材。官网沿用本地已有文件，不下载、不补发、不校验旧版。历史缺失或各处记录不同不影响新包发布。失效的下载链接返回 404，并提供官方下载入口。旧客户端专用的过渡更新源独立维护。
