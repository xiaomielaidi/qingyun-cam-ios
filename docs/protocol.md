# 箐云推流助手 — 逆向出的通信协议

分析对象（PC 端）：

- `_core/直连核心.exe`：Go 1.26，模块 `github.com/hotdogarea/boleme-ios-vcam/desktop/usb-bridge`，未剥离符号。
- `_core/app.exe` 内的 `mediamtx_manager.pyc`、`boleme_audio_service.pyc`
- `_core/推流核心.exe`：MediaMTX
- `_core/音频核心.exe`：FFmpeg full build（2024-06-06）

## 1. 局域网模式（LAN）

PC 端 `app.exe` 启动：

- `推流核心.exe`（MediaMTX，配置 `推流助手.yml`）：
  - RTMP 接收：`rtmp://0.0.0.0:1935/obs`（OBS 推流地址）
  - HLS 输出：`http://<PC-IP>:18788/obs/index.m3u8`
  - RTSP 默认：`rtsp://<PC-IP>:8554/obs`（MediaMTX 默认开启，供本机音频服务/调试）
  - API：`http://127.0.0.1:9997/v3/paths/list`
- `音频核心.exe`（FFmpeg）+ Python `BolemeAudioService`：
  - FFmpeg 参数：`-hide_banner -loglevel warning -nostdin -rtsp_transport tcp -i rtsp://127.0.0.1:8554/obs -map 0:a:0? -vn -sn -dn -ac 1 -ar 48000 -c:a pcm_s16le -f s16le pipe:1`
  - HTTP 服务：`0.0.0.0:8890`
    - `GET /health` → JSON
    - `GET /obs/audio.pcm` → 连续裸流，响应头：
      - `Content-Type: application/x-boleme-pcm`
      - `X-Boleme-Sample-Rate: 48000`
      - `X-Boleme-Channels: 1`
      - `X-Boleme-Format: s16le`
      - `X-Boleme-Frame-Ms: 20`
  - 数据格式：48000 Hz、单声道、signed 16-bit little-endian，20 ms = 960 采样 = **1920 字节**一帧。

本插件 LAN 模式直接拉取：

- 视频：`http://<PC-IP>:18788/obs/index.m3u8`（`AVPlayerItemVideoOutput` 取 `CVPixelBuffer`）
- 音频：`http://<PC-IP>:8890/obs/audio.pcm`（`NSURLSession` 流式接收）

## 2. USB 数据线直连模式

PC 端 `直连核心.exe` 通过 usbmux（Apple Mobile Device USB）连接 iPhone 的本地 TCP 端口：

| 用途 | 默认端口 | flag |
|---|---|---|
| 视频/控制通道 | **29100**（0x71AC） | `-device-port` |
| 独立音频通道 | **29101**（0x71AD） | `-audio-device-port` |

其他默认参数：

- `-rtsp rtsp://127.0.0.1:8554/obs`（MediaMTX RTSP 源）
- `-audio-url http://127.0.0.1:8890/obs/audio.pcm`
- `-transport auto`（可选 `auto` / `usb` / `tcp`）
- `-probe` 探测：依次连接 29100、29101，两个端口都能连上即返回 `ready`。
- 无应用层握手响应：PC 端连上后直接单向写入数据包，每 1 秒发送心跳。

### 2.1 包格式（函数 `main.(*wireWriter).writePacket`）

固定 24 字节头，网络字节序（大端）：

| 偏移 | 长度 | 字段 | 说明 |
|---|---|---|---|
| 0x00 | 4 | magic | ASCII `"BLM1"`（字节 42 4C 4D 31） |
| 0x04 | 1 | version | 固定 `0x01` |
| 0x05 | 1 | type | 1=config，2=video，3=audio，4=heartbeat |
| 0x06 | 1 | flags | video 时：1=包含 IDR 关键帧，0=非关键帧；其他为 0 |
| 0x07 | 1 | reserved | 0 |
| 0x08 | 4 | payload_len | payload 字节数（大端） |
| 0x0c | 8 | timestamp | 毫秒（大端）；config 为 0 |
| 0x14 | 4 | seq | 每个连接独立递增序号，从 1 开始（大端） |
| 0x18 | N | payload | 负载 |

头部之后紧接 `payload_len` 字节负载。

### 2.2 视频通道（端口 29100）

- `type=1` **config**（H.264 SPS/PPS；函数 `main.makeConfigPayload`）：
  ```
  uint16_be sps_len | sps | uint16_be pps_len | pps
  ```
  PC 端只在 SPS/PPS 变化（含首次）时发送，之后才发送视频帧。
- `type=2` **video**（函数 `main.runOnce.func1` + `h264.AVCC.Marshal`）：
  - payload = 一个 Access Unit 的 AVCC 格式数据：`[uint32_be nalu_len | nalu]...`
  - NAL 类型 7（SPS）/8（PPS）可能也出现在 AU 内；配置包已单独下发 SPS/PPS。
  - `flags=1` 表示该 AU 含 NAL 类型 5（IDR 关键帧）。
  - `timestamp` 为相对毫秒 PTS。
- `type=4` **heartbeat**：每 1 秒一次，payload 为空，timestamp=运行毫秒。

### 2.3 音频通道（端口 29101）

- `type=3` **audio**（函数 `main.streamPCMAudio`）：
  - 从 `audio-url` 读取 1920 字节 PCM，`writePacket(bl=3, cl=0, timestamp=运行毫秒, payload=1920 字节)`
  - payload：`pcm_s16le`、48000 Hz、单声道、20 ms。
- `type=4` **heartbeat**：每 1 秒一次，payload 为空。

### 2.4 关键函数位置（供复核）

| 符号 | RVA | 说明 |
|---|---|---|
| `main.(*wireWriter).writePacket` | 0x316940 | 24 字节 `BLM1` 头写入与序号递增 |
| `main.makeConfigPayload` | 0x316e60 | 生成 SPS/PPS 配置负载 |
| `main.streamPCMAudio` | 0x317460 | HTTP 读 1920 字节 PCM 后发 type=3 包 |
| `main.runOnce.func1` | 0x3194a0 | RTSP 拉流、SPS/PPS 提取、AVCC 组帧、发 type=1/2 包 |
| `main.runPCMAudioLoop` | 0x3179a0 | 音频通道断线重连循环 |
| `main.main` | 0x31a940 | 命令行 flag 默认值（29100/29101、rtsp/audio-url） |
| `main.openDirectConnection` | 0x317020 | transport=auto/usb/tcp 连接逻辑 |
| `main.probeUSBConnection` | 0x31a3a0 | 探测 29100/29101 两个端口 |
