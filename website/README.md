# 七巧官网

官网使用独立的 HTML、CSS、JavaScript 和 SVG，功能文案及演示素材映射在 build.mjs。只从公开发行仓库构建。无需安装依赖。

在站点输出目录的 updates/构建号/ 下准备正式 DMG、ZIP、各自的 .sha256、release.txt 和公开仓库 git archive 生成的 source.zip。保留旧版下载文件。将签名清单置于 updates/stable.json，然后从仓库根目录执行以下命令。

```sh
node website/build.mjs "$SITE_OUTPUT"
```

只发布站点输出目录到 qiqiao。应用内更新与反馈使用另一个站点 qiqiao-feedback，其部署说明见 feedback/README.md。上线前核对两个站点的安装包和校验值一致，匿名访问首页、手册、短片与源码，并从旧版客户端实测更新。

发布官网前，将 DMG、ZIP 和两份校验文件上传到 Gitee 的 v版本号-构建号 发行版，例如 v1.0.0-300。未登录下载四份附件，逐项比对文件后再上线国内入口。
