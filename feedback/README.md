# 七巧反馈与更新服务

POST /v1/feedback 接收应用主动提交的文字和最多三张 JPEG。沿用旧版 publish 字段兼容已安装的客户端。新反馈只写入 Netlify Blobs 私有 inbox，每条记录包含回执、时间、文字与去掉元数据的截图。无自动转发，无需 GitHub 令牌。旧的 /v1/images/ 仅服务历史公开的 receipts，无法读取 inbox。

在本目录登录 Netlify CLI 并确认所链接站点是 qiqiao-feedback。用 netlify blobs:list inbox --prefix reports/ 查看编号。用 netlify blobs:get inbox reports/编号 --output 沙盒目录/反馈.json 在私有目录查阅单条反馈。不要把导出内容提交到仓库。按用户请求删除对应记录，删除后同一提交将再次受理。每天 UTC 上限 100 条，另有 IP 限流。

先 npm ci 和 npm test。部署前保留 public/updates 中已发布的文件和签名清单，禁止从空目录直接部署。通过 node stage-update.mjs 生成新清单，核验签名与下载包后再部署。官网使用独立站点 qiqiao，不携带反馈函数或密钥。
