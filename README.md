# QingFengCam — 箐云/播了么推流助手 iOS 注入插件（复刻版）

配合 PC 端「箐云推流助手（授权版）」使用：把 PC 上 OBS 推过来的画面/声音替换进 iPhone 直播 App（抖音/快手等）的摄像头与麦克风预览及直播流。

> 这是从 PC 端逆向出的协议重新实现的**手机端注入插件**，不是普通 App Store App。
> 必须依赖 **TrollStore（巨魔）+ 注入器（如 TrollFools）** 注入到目标直播 App 中；普通安装无法做到。
> 请在合规、授权的前提下用于自有内容/测试；修改第三方 App 违反其用户协议，存在封号风险。

## 逆向结论（PC 端协议）

完整协议见 [`docs/protocol.md`](docs/protocol.md)。核心：

- **LAN 模式**（PC 工具正常启动服务即可）：
  - 视频 HLS：`http://<PC-IP>:18788/obs/index.m3u8`
  - 音频 PCM：`http://<PC-IP>:8890/obs/audio.pcm`（48 kHz 单声道 s16le，1920 字节 = 20 ms）
- **USB 数据线模式**（PC 工具点“检测手机/开启直连”）：
  - 使用 usbmux 连接手机 TCP 端口 **29100**（视频/控制）和 **29101**（独立音频）
  - 自定义 `BLM1` 封包（24 字节头 + payload）：
    - `type=1`：SPS/PPS 配置（`u16be+sps+u16be+pps`）
    - `type=2`：H.264 AU，AVCC 四字节长度前缀 NALU，`flags=1` 为 IDR
    - `type=3`：音频 PCM（48 kHz 单声道 s16le，1920 字节）
    - `type=4`：心跳（每秒）
  - 手机插件只需监听端口读取数据，无需回包；`-probe` 只检测两个端口是否可连接。

## 已实现功能

- **摄像头替换**
  - Hook `AVCaptureVideoDataOutput` 的 `setSampleBufferDelegate:queue:`，用代理替换回调里的 `CMSampleBuffer`。
  - 按原摄像头 buffer 的分辨率/像素格式，用 CoreImage 进行等比填充缩放并生成新的 `CMSampleBuffer`。
  - 摄像头帧到来时用电脑画面替换；断流/未开启 3 秒后自动回退原摄像头。
- **开播前预览替换**
  - Hook `AVCaptureVideoPreviewLayer` 的 `initWithSession:` / `setSession:`，在其上叠加 `AVSampleBufferDisplayLayer` 显示电脑画面。
- **麦克风替换**
  - Hook `AVCaptureAudioDataOutput` 的 `setSampleBufferDelegate:queue:`，把电脑 PCM 重采样到原采集格式（Float32/Int16、单/双声道、目标采样率）并替换 `CMSampleBuffer`。
- **LAN 模式**
  - `AVPlayerItemVideoOutput` 拉 HLS，`NSURLSession` 拉 PCM 流，断线自动重连。
- **USB 直连模式**
  - 常驻监听 29100/29101（方便 PC 端“检测手机”探测），解析 `BLM1`，VideoToolbox 硬解 H.264，PCM 入队。
  - 默认收到 USB 数据包自动开启替换（`autoEnableUSB`），与 PC 端“检测手机 → 开启直连”流程配合。
- **悬浮控制面板**
  - 悬浮球单击开关替换；长按打开配置面板：模式（自动/局域网/USB）、电脑 IP、摄像头/麦克风开关、实时状态与统计。

## 目标 iOS / 安装方式

当前没有确定手机型号，请优先选择满足以下条件的设备：

1. **支持 TrollStore 的 iOS 版本**（例如 iOS 14.0–16.6.1 或 17.0，视机型和 TrollStore 兼容表而定；越新的 iOS 越可能没有安装方式）。
2. 该 iOS 版本仍能安装/运行你选择的**最新版抖音**（抖音版本对最低系统有要求，需要两边都满足；建议 iOS 16.x 左右的机型）。
3. 已安装 TrollStore，并安装 TrollFools（或同类巨魔注入器）。

安装步骤：

1. 用 GitHub Actions 或 macOS + Xcode 构建得到 `build/QingFengCam.dylib`（见下文）。
2. 在手机上确认 TrollStore 与 TrollFools 已安装。
3. 打开 TrollFools，选择已安装的抖音（`com.ss.iphone.ugc.Aweme`）/快手（`com.jiangjia.gif`），注入 `QingFengCam.dylib`；如注入器要求，让其自动重签。
   - 若抖音是 App Store 加密版本且注入器无法直接处理，需要先获得解密后的 IPA 再注入重签（不同注入器能力不同）。
4. 启动抖音，页面出现可拖动的 **“替换画面/替换中”** 悬浮球即注入成功。

> 注：`QingFengCam.plist` 仅用于越狱/TrollStore 系统级 tweak 安装（按 Bundle ID 过滤）；TrollFools 直接注入 dylib 时不使用该过滤文件，但本插件本身不限制目标 Bundle，可注入到任意使用 AVFoundation 采集的直播 App 做测试。

## 使用

### 局域网

1. 电脑打开「箐云推流助手」，启动电脑端推流服务；OBS 推流到 `rtmp://127.0.0.1:1935/obs`（串流密钥留空）。
2. 手机和电脑同一 Wi-Fi。
3. 长按抖音内悬浮球打开面板：模式选“局域网/自动”，填写电脑局域网 IP，点“保存并重连”。
4. 单击悬浮球开启“替换中”；此时摄像头预览应变成电脑画面，声音也会被替换（打开“替换麦克风”）。

### USB 数据线直连

1. 数据线连接 iPhone 与电脑，信任电脑；打开已注入插件的直播 App。
2. 保持直播 App 在前台（插件在进程内监听 29100/29101）。
3. 在 PC 工具中点击“检测手机”/“开启直连”。PC 会连接 29100/29101 并推流；插件收到配置/画面后会自动开启替换（也可手动开关）。
4. 面板显示“USB 画面通道已连接 / USB 声音通道已连接”后，在直播 App 中开启画面替换/开播。

日志：在 Mac 控制台或 `idevicesyslog` 过滤 `[QingFengCam]`。

## 构建

### 方式 A：GitHub Actions（无需本地 Mac）

把本目录推送到 GitHub 仓库，Actions 会自动运行 `.github/workflows/build.yml`，在 `macos-15` 上用 Xcode 编译并上传 `QingFengCam.dylib` 产物。

### 方式 B：macOS + Xcode 本机

```bash
chmod +x scripts/build-dylib.sh
bash scripts/build-dylib.sh
# 产物：build/QingFengCam.dylib（lipo 合并 arm64 + arm64e）
```

### 方式 C：Theos

```bash
export THEOS=~/theos
make package
# dylib 在 .theos/obj/... 或解包 .deb 后取出
```

## 已知限制 / 适配最新版抖音

- 本插件 hook 的是**系统 AVFoundation 层**，不依赖抖音内部混淆类名，理论上对版本更新更稳；但若新版抖音改用自定义采集管线（如 Metal 直接读摄像头、私有 Camera 接口、或麦克风改用 `AVAudioEngine/AudioUnit` 而非 `AVCaptureAudioDataOutput`），对应功能可能不生效。
  - 视频/预览不生效：看日志确认是否调用了 `setSampleBufferDelegate:queue:` / `AVCaptureVideoPreviewLayer`；必要时再加 hook。
  - 声音不生效：先在设置中确认原 App 使用 `AVCaptureAudioDataOutput`；若走 `AVAudioEngine installTapOnBus:` 需要再补一个音频 tap hook（当前版本未实现）。
- 不同抖音版本的相机分辨率/格式不同：插件按原 `CMSampleBuffer` 的尺寸/像素格式自动匹配，等比铺满裁切。
- LAN 模式使用 MediaMTX 自带 HLS，延迟通常 2–6 秒（与原 PC 工具 LAN 模式一致）；需要更低延迟可以把视频源改成 RTSP（`rtsp://PC:8554/obs` + 自写 RTP/VideoToolbox 解包）。
- 音频替换按原 `CMSampleBuffer` 的采样数/格式重采样，若丢包短时用静音补齐；极长时间运行可能存在毫秒级漂移，可按需加入时间戳对齐。
- 请勿用于无人直播欺诈、冒充他人等违规用途；账号与法律风险由使用者自行承担。

## 目录结构

```
Sources/QYCommon.h/.m          公共定义、BLM1 协议常量、日志
Sources/QYConfig.h/.m          配置持久化（开关/模式/IP/端口）
Sources/QYMediaPipeline.h/.m   媒体管线：HLS/PCM 源、H.264 解码、BLM1 TCP 监听、SampleBuffer 生成
Sources/QYController.h/.m      控制器：源管理、USB/LAN 路由、预览浮层、状态
Sources/QYHooks.m              AVFoundation hook（视频/音频代理、预览层）
Sources/QYOverlay.h/.m         悬浮球与配置面板
docs/protocol.md               逆向得到的 PC 端协议
scripts/build-dylib.sh         macOS clang 直接构建脚本
.github/workflows/build.yml    GitHub Actions 自动构建
```

## 注意

本目录是源码工程，当前环境为 Windows，无法在本机完成 iOS 编译与真机验证；请用上面的 macOS/GitHub Actions 完成首次构建，然后按真机日志（`[QingFengCam]`）对具体抖音版本做一次联调。
