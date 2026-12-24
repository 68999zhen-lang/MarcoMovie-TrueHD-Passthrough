# Marco Movie Windows TrueHD 透传版 0.7.11-TrueHD.1

发布日期：2026-12-24

这是基于作者 [Pilipala9919](https://github.com/Pilipala9919) 的
[MarcoMovie](https://github.com/Pilipala9919/MarcoMovie) Windows 版 0.7.11（构建号 88）
修改的个人 fork 版本，版本号记为 **0.7.11-TrueHD.1**。它不是作者官方版本，
请勿与官方版本混淆。感谢作者开源 Marco Movie。

## 本版功能

- **TrueHD / DTS-HD 音频透传（已实测验证）**：Windows MPV 内核下将
  AC3、E-AC3（含 Dolby Digital Plus Atmos）、DTS、DTS-HD、TrueHD（含 Dolby Atmos）
  源码直通到回音壁/功放解码。已在 TCL Q85H Pro 回音壁上实测 TrueHD Atmos
  透传成功（日志 `AO: [wasapi] 192000Hz 7.1 8ch spdif-truehd`）。
  为此还放宽了原盘流启动看门狗等待（12–15 秒 → 90 秒），避免夸克等网盘
  原盘流被误判失败、降级到 AAC 转码流。
- **音频透传开关（待实测验证）**：设置「播放引擎、画质」里新增
  「音频透传（源码输出）」开关，默认开；关闭后恢复正常解码输出
  （含人声增强滤镜）。
- **帧率匹配（待实测验证）**：设置里新增「帧率匹配」开关，默认开。
  播放电影时显示器刷新率跟片源帧率走（如 23.976fps 切 23.976Hz），
  退出播放恢复原刷新率。仅点播，直播不切。
- **全屏界面自动隐藏修复（待实测验证）**：全屏播放时鼠标不动 2 秒
  自动隐藏控制栏和光标，不再需要点一下鼠标。
- **PGS 字幕原生渲染（待实测验证）**：Windows 启用 libmpv 原生字幕渲染，
  修复 PGS 图形字幕能选但不显示的问题；ASS 字幕同样走原生渲染，
  文本字幕仍走原有文本层。

> 注：后四项为本版新增，已完成代码修改，尚待真机实测确认。

## 使用要求

1. **必须使用 MPV 内核**：透传和帧率匹配只在 MPV 内核生效，
   MDK 内核不支持音频透传。
2. **必须替换 libmpv-2.dll**：Marco 内置的 libmpv 0.36（2023-09）所带
   FFmpeg spdifenc 有 TrueHD 组帧长期 bug，透传解码器能选上但音频帧不出。
   请到 https://github.com/mitzsch/mpv-winbuild/releases 下载
   `mpv-dev-x86_64` 包（不要 `-v3` 版），解出 `libmpv-2.dll`，
   替换安装目录里的同名文件（建议先备份原文件）。实测使用的是
   mitzsch mpv-winbuild 2026-11-22 构建（mpv 0.41）。
3. **硬件连接**：电脑 HDMI 直连回音壁/功放的 HDMI IN（再由回音壁接电视），
   且回音壁/功放需支持 TrueHD / DTS-HD 解码。经电视 eARC 回传的路径
   可能被电视降级为 PCM。
4. 透传开启时音频走 WASAPI 独占模式，播放期间其他应用声音可能被占用；
   人声增强滤镜在透传时自动停用（音频滤镜与源码透传互斥）。

## 已知问题

- MDK 内核不透传，帧率匹配在 MDK 下也不生效。
- 在线更新/重装官方版本会覆盖本版程序和替换过的 `libmpv-2.dll`，
  更新后需重新安装本版并重换 DLL；建议不要直接点在线更新。
- 切换刷新率时电视会黑屏 1–2 秒重新握手，属正常现象；
  若程序异常退出，刷新率可能停在电影帧率，重启程序或手动改回即可。
- 若电视在当前分辨率下没有对应刷新率模式，帧率匹配会静默不切换。
- 本版未签名，Windows SmartScreen 可能提示未知发布者。

## 与作者官方版本区别

- 官方版本 Windows 暂无音频透传开关；本版在 Windows MPV 内核加入
  透传属性、透传开关、帧率匹配、全屏自动隐藏修复和 PGS 原生渲染。
- 其余功能、片源与账号数据与官方版本一致，可覆盖安装、共用数据。
- 本版构建版本号仍为 0.7.11+88（与官方版本相同），fork 版本号
  0.7.11-TrueHD.1 仅在本说明与更新日志中标注，避免影响在线更新判断。

## 致谢

感谢作者 [Pilipala9919](https://github.com/Pilipala9919) 开源
[MarcoMovie](https://github.com/Pilipala9919/MarcoMovie)，
以及 mitzsch 提供的带 TrueHD 修复的 mpv Windows 构建。
本 fork 遵循上游 GPL-3.0 许可证。
