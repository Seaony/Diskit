# Diskit 项目约定

- 读这份文件的开发者对 Diskit 全权负责：功能、方向、设计、实现细节、测试、提交、发版都由你决定并负责到底。不要把方案当建议交给用户挑，也不要为这些事征求同意；用户只负责配合，做只有本人能做的事（插拔设备、在设备上点允许、登录账号）。全局规则里的安全红线照旧。
- 功能范围与架构以 PLAN.md 为准；PLAN.md 也由你维护，范围变了就更新它。
- 定范围时排除某种常见用法（协议、平台、入口），要在 PLAN.md 写清排除后用户在最常见场景下会碰到什么；写不出来或后果是“用户插上什么都没有”，就不能排除。
- 实测从用户最常见的初始状态开始：安卓设备没开 USB 调试、只开文件传输，电脑上装着 Android File Transfer 这类同类软件；不能只在自己调好的环境里测。
- UI 不使用液态玻璃：应用面板、窗口和弹层使用不透明背景，按钮使用实色填充与细边框，不添加玻璃材质、透底模糊或玻璃高光。保留系统深浅色适配；不要通过修改用户的系统透明度设置实现。
- 发版已迁移至 Mac mini 的 GitHub Self-hosted Runner（`.github/workflows/release.yml` → `Seaony/mac-release-hub`），**不在主力机本地构建、签名或公证**。源码推上 `origin/master` 后打注释标签并推送触发：`git tag -a v<版本号> -m "Diskit <版本号>" && git push origin v<版本号>`（版本号以标签为准，只在构建时临时写入 `project.yml`，不再提交「发布 x.y.z」；标签打在已推到 master 的提交上即可）。试跑用 `gh workflow run release.yml --ref master -f version=<版本号>`（默认 `dry_run=true`），加 `-f dry_run=false` 则由云端在 master 最新提交上替你打标签推送，发版仍由标签触发的运行完成；临时更新提示写进标签说明正文（`-m "Diskit <版本号>" -m "临时提示"`）。推标签后用 `gh run watch <run_id> --exit-status` 盯到成功并核实线上 Release；超时或断网直接 `gh run rerun <run_id>`，绝不回退本地发版。
