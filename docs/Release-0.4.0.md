# ConsoleFlow 0.4.0 · 低延迟预览 / Low-latency preview

[简体中文](#简体中文) · [English](#english)

## 简体中文

下载 **ConsoleFlow-0.4.0-macOS-universal.zip**，解压后打开 ConsoleFlow。需要 macOS 12 或更新版本和 Metal GPU。启动时为本地测试信号，点击「开始采集」才会访问所选视频输入。

- 界面默认跟随系统语言。点击地球图标切换简体中文、英文或跟随系统，选择会自动保存。
- 低延迟显示优先使用 Metal 运动估计。「补帧 → 算法 → 原帧优先（实验）」可让原始画面先显示，随后预测运动。快速转向时可能变形。
- 按 ⌘T 比较当前屏幕和输入下的各组设置。⌘0 可随时切换到原画直显。
- 支持 10 位 PQ / HLG 输入处理、EDR 预览和 SDR 色调映射。需要采集卡和驱动实际提供相应信号。真实 HDR 采集设备仍待验证。

本预览版使用本地临时签名，**没有 Developer ID 签名和 Apple 公证**。若系统阻止打开，请下载源码，在装有 macOS 26 或更新 SDK 的 Xcode 环境中运行 `./Scripts/build.sh`。无需关闭系统安全保护。

## English

Download **ConsoleFlow-0.4.0-macOS-universal.zip** for Apple silicon or Intel Macs running macOS 12 or newer with Metal. The application starts with a local demo. Select **Start Capture** to use a video input.

- Use the globe menu to follow the system language or switch to English or Simplified Chinese.
- Automatic now favors Metal for low latency. **Frames → Method → Real first (beta)** presents originals before predicting motion. Sudden turns may cause artifacts.
- Press ⌘T to benchmark the current setup or ⌘0 for direct preview.
- 10-bit PQ / HLG processing, EDR output and SDR tone mapping require appropriate hardware. Physical HDR capture cards and native Intel hardware need additional testing.

This preview is ad hoc signed. **No Developer ID signature or Apple notarization.** If Gatekeeper blocks the downloaded build, review the source and run `./Scripts/build.sh` with Xcode and the macOS 26 SDK or newer. Leave system security protections in place.

MIT License · ConsoleFlow contributors
