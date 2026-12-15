# 七巧反馈服务

Netlify 独立站点提供 `POST /v1/feedback`。GitHub 目标固定为本项目的公开 Issues。客户端只在用户点击「向开发者提交」后发送内容。截图以 JPEG 存入 Netlify Blobs，仅在取得议题编号后通过 /v1/images/ 公开提供。撤下截图时需同时删除对应的图片对象和议题中的引用。不要在测试中使用真实个人信息。

## 维护

使用 Node.js 22 或更新版本，在本目录执行 `npm ci` 和 `npm test`。在 Netlify 连接自己的独立项目，生产上下文配置 `QIQIAO_ISSUES_TOKEN`，将 GitHub 细粒度令牌限制到一个仓库的 Issues 读写。定期轮换，到期前在生产环境替换并重新部署。不要将令牌放在客户端、代码、构建输出或仓库中。部署使用 `netlify deploy --prod --no-build --dir public --functions netlify/functions`。仅允许受信任的维护者部署，不自动构建外部贡献者的代码。分叉项目请同时更换服务地址及目标仓库。

## 验收

- GET 同一路径检查服务配置。ready 只表示已配置环境变量，不能证明 GitHub 授权有效。
- 缺少公开发布指令、标题为空等输入返回 400。正常提交返回 GitHub 分配的正整数 number。
- 每个 IP 每分钟最多 5 次请求，整个服务每天最多尝试创建 100 次。超额后返回 429。
- Netlify Blobs 保存每日计数、请求摘要及编号，不存正文。重试同一份草稿使用相同的 id。若上次写入结果不明，查询最近 100 条 GitHub 记录核对标记。仍不能确认时返回 409，避免重复发布。必要时由维护者在 GitHub 人工核对。

## 正式版更新

使用 `v版本号+构建号` 发布正式版，保证旧客户端可以区分相同版本号的构建。核验通用 ZIP、同名 .sha256 和 release.md 后，运行 `node stage-update.mjs ARCHIVES v1.0.0+298 PRIVATE_KEY public/updates`。使用与客户端内置公钥配对的 Ed25519 PEM 私钥，私钥留在部署目录和仓库之外。保留原有下载路径，部署时同时包含反馈函数。发布后验证 stable.json 的签名、镜像 ZIP 和 GitHub 下载的一致性，再测试旧版升级。更新清单只服务正式版，定制仓库继续使用自己的发布源。
