# TUGEN fork of react-native-webrtc

Локальный форк для TUGEN — лаунчера Minecraft на React Native Windows (New Architecture / Fabric)
с поддержкой сборки под macOS (react-native-macos).

## От чего ответвлено

- Upstream: https://github.com/react-native-webrtc/react-native-webrtc.git
  (в клоне remote называется `upstream`, чтобы случайно не запушить в чужой репозиторий)
- Тег upstream: `124.0.8` (`package.json`: `"version": "124.0.8"`)
- Коммит upstream: `b9b5ded6c5c0282f5e2d4107b9b740a6c8ca09d4` (`release: 124.0.8`)
- Ветка форка: `tugen-desktop`
- Тег форка: `v124.0.8-tugen-desktop.1`
- Исходный патч (patch-package): `bak/tugen.launcher/patches/react-native-webrtc+124.0.8.patch`
  в репозитории `tugen.launcher`; в upstream-тег он применён с `-p3` (пути в патче идут от
  `node_modules/react-native-webrtc/...`). Изменения перенесены в корень репозитория.

## TUGEN-коммиты

1. `TUGEN: macOS и React Native Windows поддержка для react-native-webrtc 124.0.8` — перенос
   патча из `bak/tugen.launcher/patches/react-native-webrtc+124.0.8.patch` (26 файлов).

Что изменено и зачем:

### macOS (react-native-macos)

- `ios/RCTWebRTC/I420Converter.h/.m`, `ios/RCTWebRTC/SampleBufferVideoCallView.h/.m` —
  iOS-только код обёрнут в `#if !TARGET_OS_OSX`, чтобы не ломать сборку под macOS.
- `ios/RCTWebRTC/PIPController.h/.m` — на macOS картинки в картинке нет: под
  `#if TARGET_OS_OSX` сделан пустой `PIPController` на AppKit (`NSObject`), на iOS остаётся
  прежняя реализация через `AVKit`.
- `ios/RCTWebRTC/RTCNSFrameView.h/.m` (новые файлы) — собственный вид-рендерер для macOS.
  В WebRTC от Jitsi для macOS нет `RTCMTLNSVideoView` (заголовок есть, класса в бинарнике нет).
  `RTCNSFrameView` рисует кадры через `CALayer`: `CVPixelBuffer` с `IOSurface` (камера и
  аппаратный декодер) показывается как есть, I420 (программные VP8/VP9) переводится через
  Accelerate/vImage в BGRA в буфер из `CVPixelBufferPool`. Поддерживает `fill`
  (cover/contain), зеркалирование и поворот кадра.
- `ios/RCTWebRTC/RTCVideoViewManager.m` — на macOS `UIView` подменяется на `NSView` (в
  react-native-macos нет UIKit), вместо `RTCMTLNSVideoView` используется `RTCNSFrameView`,
  зеркалирование и `objectFit` прокидываются в его свойства.
- `ios/RCTWebRTC/VideoCaptureController.m` — iOS-только `multitaskingCameraAccess` и KVO по
  `systemPressureState` обёрнуты в `#if !TARGET_OS_OSX`.
- `ios/RCTWebRTC/WebRTCModule+RTCAudioSession.m` — вызовы `AVAudioSession` в
  `audioSessionDidActivate`/`audioSessionDidDeactivate` обёрнуты в `#if !TARGET_OS_OSX`.
- `ios/RCTWebRTC/WebRTCModule+RTCMediaStream.m` — iOS-только типы камер (`UltraWide`,
  `Telephoto`, `Dual`, `DualWide`, `Triple`) исключены из `enumerateDevices` на macOS.

### React Native Windows / New Architecture

- `src/EventEmitter.ts`, `src/MediaDevices.ts`, `src/MediaStream.ts`,
  `src/MediaStreamTrack.ts`, `src/Permissions.ts`, `src/RTCAudioSession.ts`,
  `src/RTCDataChannel.ts`, `src/RTCPeerConnection.ts`, `src/RTCRtpReceiver.ts`,
  `src/RTCRtpSender.ts`, `src/RTCRtpTransceiver.ts`, `src/getDisplayMedia.ts`,
  `src/getUserMedia.ts`, `src/index.ts` — React Native Windows без моста отдаёт модули через
  `TurboModuleRegistry`, поэтому `const { WebRTCModule } = NativeModules;` заменено на
  `const WebRTCModule = NativeModules.WebRTCModule ?? require('react-native').TurboModuleRegistry.get('WebRTCModule');`.
- `src/Permissions.ts` — `Platform.OS === 'windows'` добавлен в ветки
  `checkPermission`/`requestPermission` рядом с `ios` и `macos`, иначе получаем
  `TypeError('Unsupported platform.')`.

## Репозиторий форка на GitHub

Репозиторий-форк на GitHub нужно создать отдельно (сейчас в клоне нет remote `origin`, есть
только `upstream`, указывающий на оригинальный react-native-webrtc). После создания репозитория:

```bash
git remote add origin <URL-вашего-форка>
git push -u origin tugen-desktop
git push origin v124.0.8-tugen-desktop.1
```

## Как перебазировать на новый upstream

1. Получить новые теги из upstream:
   ```bash
   git fetch upstream --tags
   ```
2. Проверить нужный тег (например, `124.0.9`):
   ```bash
   git show 124.0.9:package.json | grep '"version"'
   ```
3. Перебазировать ветку `tugen-desktop` (коммит с патчем) на новый тег:
   ```bash
   git checkout tugen-desktop
   git rebase 124.0.9
   ```
   При конфликтах в `ios/RCTWebRTC/*` и `src/*` разбирать вручную, сохраняя суть изменений
   (macOS-обёртки и fallback на `TurboModuleRegistry`/`windows`). Сверить итог с патченой
   установкой в `tugen.launcher/node_modules/react-native-webrtc` и при необходимости обновить
   `bak/tugen.launcher/patches/react-native-webrtc+<версия>.patch`.
4. Поставить новый тег, например:
   ```bash
   git tag v124.0.9-tugen-desktop.1
   ```
5. Обновить этот `TUGEN.md` (версия, коммит upstream, список изменений) и запушить `tugen-desktop` и
   тег в свой `origin`.
