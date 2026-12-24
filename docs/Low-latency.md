# ConsoleFlow 0.4 · 原帧优先 / Real first

[English](#english)

打开「补帧 → 算法」，可在自动、Metal 运动估计、VideoToolbox 和原帧优先之间选择。高位深、HDR 和不支持苹果补帧的 Mac 使用 Metal 路径。

- **自动**在低延迟显示开启时优先选择常规 Metal 插帧。场景快速变化时，原帧和中间帧按时间顺序显示。对合适的信号，选择 VideoToolbox 或开启分块可比较不同的画质效果。
- **原帧优先（实验）**收到真实画面后立即安排送显。独立的 GPU 任务用最近两帧估计运动，尝试预测下一张画面。新原帧到来后取消过时的预测，预测帧不会阻止后续原帧显示。运动方向突然变化、粒子、遮挡、文字和快速镜头切换可能失真。
- **直显**关闭插帧和额外增强。按 ⌘0 可临时切换。需要最直接的操作响应、游戏已有 60 帧或不喜欢预测伪影时，建议先尝试直显。

## 同机短测

在 M2 Max、macOS 26.6.1 上，用同一模拟场景、相同窗口和显示回调测量。2560 × 1440 的 30 帧内容以 60 Hz 重复输入。应用在此测试中输出 3840 × 2160 纹理。每个 4K 组合预热约 1.75 秒，再统计约 5 秒。所有数值仅反映这次运行。

| 4K 处理方式 | 原帧中位延迟 | 原帧 P95 | 显示 fps | 生成 fps |
| --- | ---: | ---: | ---: | ---: |
| 0.3 自动，VideoToolbox | 52.3 ms | 71.2 ms | 59.4 | 30.1 |
| 0.3 手动 Metal | 24.3 ms | 37.0 ms | 60.0 | 29.9 |
| 0.4 自动，Metal | 23.5 ms | 33.1 ms | 60.0 | 29.9 |
| 0.4 原帧优先，实验 | 4.8 ms | 6.3 ms | 60.2 | 30.1 |

**测量边界。** 计时从应用收到原帧到 Metal 报告该原帧送显。这里不包含主机处理、USB 采集卡内部耗时或按键到屏幕的总延迟。0.3 至 0.4 的默认差异主要来自算法选择。原帧优先引入了新的画面质量取舍，不能用它的延迟推论其他算法的延迟。单次显示帧率可因统计边界略高于信号标称值。

另一次使用 60 Hz 外屏的模拟测速中，4K 预测模式录得 57.0 fps、原帧延迟中位数 6.6 ms，期间丢失 2 帧原画并跳过 9 张预测帧。该场景的常规自动模式约 59.7 fps、25.7 ms。对画面节奏比按键延迟更敏感时，建议先试常规补帧。

测试时没有接入游戏主机。本组数据来自可见窗口的短时测试。其他窗口覆盖预览、后台负载和显示刷新节奏均会影响结果。请用 ⌘T 在自己的实际设备和同一游戏场景中重测。推荐只根据性能筛选，无法替你判断预测效果是否合适。

## English

Select **Frames → Method**. Automatic favors Metal interpolation when Low-latency display is enabled. Real first (beta) presents incoming originals immediately and uses a separate GPU task to predict motion from the latest pair. A new original invalidates older predictions. Fast turns, disocclusions, particles and fine text may look worse. For native 60 fps games try direct preview (⌘0).

The table reports the original frame's app-arrival-to-presentation time in a short M2 Max test using a repeated 30 fps demo at 1440p60, scaled to 4K in a window. Results exclude the controller, game engine and capture card. The automatic backend changed between versions. Prediction is a separate technique. Run the benchmark (⌘T) with a moving game to check your setup.
