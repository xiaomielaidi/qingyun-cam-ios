#ifndef QYCommon_h
#define QYCommon_h

#import <Foundation/Foundation.h>
#import <stdint.h>
#import <CoreMedia/CoreMedia.h>
#import <CoreVideo/CoreVideo.h>
#import <AudioToolbox/AudioToolbox.h>
#import <AVFoundation/AVFoundation.h>

// Defaults matching the PC tool "箐云推流助手 / 播了么直连核心"
#define QY_DEFAULT_HLS_PORT        18788
#define QY_DEFAULT_HTTP_AUDIO_PORT 8890
#define QY_DEFAULT_VIDEO_PORT      29100
#define QY_DEFAULT_AUDIO_PORT      29101
#define QY_SOURCE_SAMPLE_RATE      48000
#define QY_SOURCE_CHANNELS         1

// Wire protocol (reverse engineered from 直连核心.exe -> main.(*wireWriter).writePacket)
// Header is 24 bytes, all multi-byte integers are big-endian:
//   0x00 "BLM1"
//   0x04 version (1)
//   0x05 packet type (1=config, 2=video, 3=audio, 4=heartbeat)
//   0x06 flags (video: 1=keyframe/IDR, 0=inter)
//   0x07 reserved
//   0x08 uint32 payload length
//   0x0c uint64 timestamp (ms)
//   0x14 uint32 sequence
#define QY_WIRE_HEADER_SIZE        24
#define QY_PKT_CONFIG              1
#define QY_PKT_VIDEO               2
#define QY_PKT_AUDIO               3
#define QY_PKT_HEARTBEAT           4
#define QY_WIRE_MAX_PAYLOAD        (32u * 1024u * 1024u)

// H.264 config payload (main.makeConfigPayload):
//   uint16_be sps_len | sps | uint16_be pps_len | pps
// Video payload (h264.AVCC.Marshal):
//   concatenated [uint32_be nalu_len | nalu]
// Audio payload:
//   raw pcm_s16le, 48000 Hz, mono, 20 ms frames (960 samples = 1920 bytes)

static inline uint16_t QYReadBE16(const uint8_t *p) {
    return (uint16_t)(((uint16_t)p[0] << 8) | p[1]);
}

static inline uint32_t QYReadBE32(const uint8_t *p) {
    return ((uint32_t)p[0] << 24) | ((uint32_t)p[1] << 16) |
           ((uint32_t)p[2] << 8)  | (uint32_t)p[3];
}

static inline uint64_t QYReadBE64(const uint8_t *p) {
    return ((uint64_t)QYReadBE32(p) << 32) | (uint64_t)QYReadBE32(p + 4);
}

void QYLog(NSString *fmt, ...);
NSString *QYLogText(void);
void QYInstallCrashHandlers(void);
void QYInstallAudioHooks(void);

#endif /* QYCommon_h */
