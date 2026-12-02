# 斐讯 R1 的 Windows 投音与延迟测试

在 Windows 上通过 Stream To Speaker 把系统声音投到斐讯 R1。AirPlay 适合追求较低延迟的场景，DLNA 兼容层用于仍需使用 DLNA 的情况。附带一个离线页面，用手机录像估算从屏幕发出同步信号到音响出声的时间。

## 实测效果

以下结果来自一台斐讯 R1、Windows 和 Stream To Speaker 0.2.0 的组合。

| 方案 | 观察结果 | 测量口径 |
| --- | --- | --- |
| AirPlay 低延迟 | **300 毫秒**缓冲，R1 握手报告下限 **250 毫秒**。R1 实际发出了测试音。试听音乐并对照歌词时，未察觉明显的出声延迟或歌词错位。 | 300 毫秒来自有效会话的 AirPlay 同步日志。歌词对照是单一环境下的主观试听，端到端出声延迟尚无声学测量结果。 |
| 原版 DLNA | 两次事件订阅各超时约 10 秒，实时 WAV 播放仍可能无声。 | Stream 日志和 R1 的实际 HTTP 响应。 |
| 兼容层 DLNA | R1 实际出声。一次对照测试中，两项订阅均在 1 秒内完成。连续播放时观察到约 **20 秒**落后。 | 20 秒取自取流经过时间与 R1 播放位置的差值。取样时设备处于连续播放状态。 |
| 手机闪屏测量 | 测试页发出四组闪光和提示音，可用于估算实际延迟。 | 同一段原视频中，逐组比较首个白屏帧与声音起点。 |

300 毫秒和 20 秒分别来自协议设定和播放器进度，不能用来计算端到端延迟的降幅。接收端实现、固件和网络条件会影响结果。

## 推荐设置：AirPlay

1. 从 [Stream To Speaker 官方发布页](https://github.com/Mihonarium/StreamToSpeaker/releases) 安装 Windows 版本。R1 和电脑连接到同一个局域网，R1 的 AirPlay 接收服务要开启。
2. 在 Stream 中选中 R1 的 AirPlay 条目。示例名称是 `Airplay-r1`。在该扬声器的传输方式中选 **Less delay**，起始值设为 **300 ms**。设定过低造成断音时，可以适当调高后重新连接。 [Stream 的延迟说明](https://github.com/Mihonarium/StreamToSpeaker/blob/v0.2.0/TECHNICAL.md#delay)
3. 将电脑的输出切到 Stream To Speaker，播放一段内容确认音源来自 R1。

### 登录时自动连接

可以用 Windows 任务计划程序为当前用户添加一个**登录时**触发器，延迟 30 秒，让 WLAN 先连接。任务设为只在用户登录时运行。操作选择 Stream 的可执行文件，参数如下。将扬声器名称换成这台电脑上实际显示的名称。

```text
--startup --player "Airplay-r1" --no-discovery --no-sendspin
```

创建后手动运行一次任务，确认能连上 R1。若之前已启用 Stream 自身的登录启动，关闭旧启动项以免实例冲突。自动连接期间，电脑的声音会切到 R1。 [Windows 登录触发器文档](https://learn.microsoft.com/en-us/windows/win32/taskschd/logontrigger-delay)

## 备选：DLNA 兼容层

适用于设备能被发现，普通音频文件能播，而 Stream 的实时音频无声或连接卡住的情况。需要 Windows、Python 3.10 或以上版本及已安装的 Stream To Speaker 0.2.0。先从托盘退出原版 Stream。然后在项目目录打开 PowerShell，运行下面的命令。

```powershell
py -3 .\dlna-bridge.pyw --speaker 192.0.2.20
```

用 R1 的实际局域网 IPv4 地址替换 `192.0.2.20`。如果设备描述的端口不是 `38520`，加 `--speaker-port <端口>`。如果 Stream 安装在自定义位置，加 `--stream-exe "<可执行文件完整路径>"`。脚本会打开 Stream 并选中兼容条目。关掉 Stream 窗口可结束投音。

兼容层读取到 R1 的订阅状态和 SID 后立刻回给 Stream，使 Stream 能确认 R1 的初始事件通知。它还把 WAV 和 HTTP 的长度字段改为一致的有限长度，使测试设备能持续播放。每次连接最长约 1 小时。兼容层在本机运行，仅将指定 R1 的请求转给本次 Stream 实例。

## 用手机实测出声延迟

1. 双击 [latency-test.html](latency-test.html)，在电脑的 Edge 或 Chrome 打开。
2. 手机靠近 R1，用普通视频模式以 60 帧/秒拍到电脑屏幕和 R1 的声音。把闪光区完整置于画面内。
3. 点「开始测试」，录完四次闪光和提示音。用能查看视频帧和音轨波形的编辑器打开原片，逐组取音频起点时间减去首个白屏帧时间，再取中位数。
4. 记录每组差值和录像帧率。60 帧/秒时一帧约 16.7 毫秒，摄像头同步、屏幕刷新和麦克风到 R1 的距离也会带来误差。

## 许可

本仓库中的脚本、测试页面和文档采用 [MIT 许可证](LICENSE)。Stream To Speaker 由上游单独分发并适用其许可证。 [上游已发布二进制许可](https://github.com/Mihonarium/StreamToSpeaker/blob/v0.2.0/LICENSE-BINARIES.md)

