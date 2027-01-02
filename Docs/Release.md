# GitHub Pages 与自动打包发布

## 展示页

站点源码位于 `site/index.html`，无构建依赖；默认从 GitHub Releases 查询最新的正式版本（不使用草稿或预发布）。仅当 `MojiDeck-macOS.zip` 的下载地址与仓库、当前正式版本标签和文件名完全匹配时才显示直接下载。校验文件也按同一规则校验后提供链接。API 不可用、无正式版本或资产名不匹配时回退到 Release 页面，不伪造下载信息。

仓库所有者或维护者需在 **Settings → Pages → Build and deployment → Source → GitHub Actions** 启用 Pages。合入主分支并成功运行 Pages workflow 后，地址预计为 https://battery-rar.github.io/MojiDesk/ 。只有部署成功的回执才代表站点已上线。

## 构建与发布

- macOS CI 使用公开仓库标准 `macos-26` Runner 和 Xcode 26+，运行测试、编译 universal (arm64 与 x86_64) 应用、验证架构和签名，校验包内的模型、词表和许可文件，生成并验证 SHA-256，解压 ZIP 后再检查签名和双架构。PR 不需要签名密钥，不上传模型二进制或发布 Release。
- 维护者核实所有随包模型/资源的公开分发条件后，在 Settings → Secrets and variables → Actions → Variables 设置仓库变量 `MOJIDESK_DISTRIBUTION_APPROVED=true`。未设置时仅构建与校验，不上传二进制，也不会创建 Release 草稿。手动运行仅验证构建。要生成草稿，推送与 Xcode 的 `MARKETING_VERSION` 一致的 `vX.Y.Z` tag。构建测试全部通过后，流水线创建 **草稿** Release 并附带构建资产，不覆盖既有 Release；如果失败，查看日志，而非重新发布同名版本。
- 当前应用配置是临时签名、未公证。正式分发前应确认应用 bundle ID、Developer ID 签名、公证与模型权重/词表、第三方资源的分发条件；参考 [#4](https://github.com/Battery-rar/MojiDesk/issues/4)。不建议通过关闭 Gatekeeper 来安装。维护者应针对正式发布产物重新签名、公证、打包并重新生成校验和。如果同名资产已经是合规最终产物，确认无误后由维护者发布草稿。
- 发布完成后，展示页会直接从 GitHub 获取最新正式 Release 的下载包，不需要修改网页或重新部署。没有可用包时展示 Release 页面链接。

## 本地复现

在 macOS 26 及兼容 Xcode 上执行：

```sh
node Tools/test-site-release.mjs
bash Tools/package-release.sh /tmp/mojidesk-derived /tmp/mojidesk-dist
cd /tmp/mojidesk-dist
shasum -a 256 -c MojiDeck-macOS.zip.sha256
```

输出目录必须是新的或没有同名资产；构建不会把应用复制到系统应用目录。真机/虚拟机的 UI、快捷键、授权和推理测试仍需单独验收。
