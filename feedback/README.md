# 七巧反馈与更新服务

构建 311 起，官网和签名清单使用 Cloudflare Pages。仅 /v1/* 进入反馈函数。反馈由用户主动提交，保存在私有 KV 中。开发者的转发服务定时取件，确认邮件发出后清理正文和截图，最长暂存 30 天。旧版本使用原有 Netlify 接口。

在 feedback 目录用 Node 24 运行 npm ci 和 npm test。自建时用 cloudflare/schema.sql 初始化 D1，将它绑定为 DB，私有 KV 绑定为 REPORTS。通过 Pages 加密配置设置独立的 RELAY_KEY。使用自己的签名密钥、客户端公钥和站点地址。不要把密钥或反馈记录放入网站目录或仓库。
