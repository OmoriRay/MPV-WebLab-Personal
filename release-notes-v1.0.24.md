# MPV WebLab Personal 1.0.24（全面瘦身与极速优化版）

- **彻底清理历史残留（瘦身 193 MiB）**：移除旧整合包残留的 ReShade `opengl32.dll` 钩子（省下退出 1.03s 阻塞）、三代旧 `libmpv` 尸体、无关 `ImPlay.exe` / DirectShow LAV 滤镜及重复脚本（`autoload.lua`、`playlistmanager.lua`）。
- **秒开秒关优化**：
  - 默认切换为 `gpu-next` + **D3D11 + Flip Model**（兼顾 HDR 直通、消除 Vulkan 切回前台短顿与慢速销毁）；
  - 退出配置保存由冷启动 PowerShell（~1,090 ms）重构为便携 Python 独占锁原子合并（**47 ms**）；
  - 精简 `mpv.conf`（移除 `gpu-next` 无效项与冲突项，`icc-3dlut-size` 调整为 `65x65x65`）；
  - 实测加载完整配置与全部脚本：**初始化 `41 ms`，退出 `164 ms`**。
- **B 站极速稳播（WebLab Safe `1.5.8`）**：预取延迟改为 `0 ms`（进页即预取），并在网页端与播放器端均加入 **官方 `upos` CDN 优选排序**（自动把慢速/抖动 MCDN/PCDN 降权到备用）。
- **单一真相源**：新增单向同步脚本 `tools/sync-weblab-to-deploy.ps1`，加固 `Build-Release.ps1` 强制以源码覆盖受管配置/脚本并永久屏蔽历史垃圾回流。
- **组件版本**：整合包 `1.0.24`（253 项文件，压缩包 224 MiB）· WebLab Safe `1.5.8` · Cookie Sync `0.5.6`。
