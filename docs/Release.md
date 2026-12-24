# 构建、测试与发布检查

## 本地准备

需要一台安装完整 Xcode 的 Mac，使用 macOS 26 或更新的 SDK 编译。0.4.0 在 Xcode 27.2 上验证。安装运行程序的 Mac 可以使用更早的系统。

```sh
./Scripts/build.sh
./Tests/verify.sh
./Tests/verify.sh --local
./Scripts/package.sh --existing
```

默认构建包含 arm64 和 x86_64。开发某一架构时可以使用 `ARCHS=arm64 ./Scripts/build.sh` 或 `ARCHS=x86_64 ./Scripts/build.sh`。使用 `SKIP_METAL=1 ./Scripts/build.sh` 可验证没有单独安装 Metal 工具链时的运行时编译路径。

脚本输出到 `dist/` 和 `.build/`。发布打包脚本会验证两种架构、最低系统、MetalFX 弱链接和签名，并解压对照可执行文件。直接运行 `./Scripts/package.sh` 会重新构建全部架构。它不会产生 Developer ID 签名，也不会向 Apple 或 GitHub 上传文件。

## 测试清单

| 检查项 | 如何验证 |
| --- | --- |
| 格式与转换 | `--check-formats` 使用本地构造的缓冲区，验证小数帧率、格式协商和打包格式转换。 |
| Metal 与 HDR | `--self-test` 在有 Metal 的机器上检查 PQ、HLG、黑白点、HDR 插帧与合成、HUD、运动估计、兼容放大和模拟信号时序。 |
| 显示器切换 | `--hdr-check` 在前台切换合成 PQ、强制 SDR 映射和普通 SDR。再手动把窗口移到另一台显示器，核对输出状态和比例。 |
| 自动测速 | `./Scripts/check-performance.sh` 使用内置动态信号检查取消、结束、恢复和推荐。测试时保持窗口可见。 |
| 本机硬件 | `--diagnostics` 仅列出能力。在界面手动选择采集卡，测试 1080p60、1440p60、4K30 和实际可用的高位深模式。 |
| Intel 路径 | 有 Rosetta 的 Apple 芯片 Mac 可用 `arch -x86_64 dist/ConsoleFlow.app/Contents/MacOS/ConsoleFlow --self-test`。还需在 Intel 原生硬件检查 GPU 支持及帧率。 |

应用参数都传给 `dist/ConsoleFlow.app/Contents/MacOS/ConsoleFlow`。前台测试及真实游戏测试的负载与离屏测试不同。自动测试不调用相机或麦克风。真实采集需要用户主动选择并授权。

## 建议征集的实机组合

1. 8 GB 内存的 M1 或 M2，使用 USB 3 采集卡做 1080p60 连续预览。分别检查直显和 2×，重点观察发热、内存占用和降载恢复。
2. Intel 集成显卡和 AMD 独立显卡的 Mac，搭配 macOS 12、13 或后续兼容系统，检查无 MetalFX 的备用路径。
3. 通过 macOS 驱动交付 P010、P210 或 v210 的采集卡，连接支持 HDR 的主机。分别在 XDR 内屏和普通 SDR 外屏验证亮度、肤色、字幕与高光。
4. 两张同名的 UVC 卡、不同音频设备、扩展坞和直连。检查热插拔、断开后的恢复、帧率菜单和监听来源。
5. 高刷屏和低刷新率屏幕之间切换、4∶3 输入及超宽屏。分别检查等比显示、实际刷新率、HUD 范围和自动测速。

## GitHub

- `.github/workflows/macos.yml` 在 macOS 26 托管环境中执行通用构建、打包检查和不依赖真实采集设备的格式测试。手动触发时保存测试产物。它不会创建 Release。
- 源码使用 MIT 许可证，应用包附带许可文本。发布前确认版本、仓库归属和签名状态。将本地构建目录、个人配置、截图中的身份信息和签名材料留在仓库外。
- 直接分发给其他用户时，建议以自己的 Developer ID 签署并公证，检查相机与音频输入权限、Hardened Runtime 及可执行文件签名。参阅 [Apple 公证文档](https://developer.apple.com/documentation/security/notarizing-macos-software-before-distribution)。Apple 公证会把构建提交给 Apple，需由发布者发起。
- 公开的校验值应对应最终发给用户的压缩包。签名或装订公证票据后，重新运行 `./Scripts/package.sh --existing`。如要保留正式签名，避免重新运行会覆盖签名的构建脚本。
- 首次发布建议标记为预览版，并附上[支持范围与已验证项](Compatibility.md)。收集实际反馈后再增加经过验证的设备条目。

## 源码归档

运行 `./Scripts/source-package.sh` 可生成源码 ZIP 和独立的 SHA-256 文件，需要 Python 3.9 或更新版本。归档采用文件清单，包含项目源码、图标、文档、测试与 GitHub 模板，排除本地 Git 历史、应用、构建目录、诊断信息和签名材料。新增对外文件时需要同步检查清单。
