# BambuGuard Mobile（iOS / Android 双端局域网监控 App）

面向**家里没有常开电脑**的拓竹 3D 打印机用户，直接在手机上完成打印机配置、实时画面监控、AI 炒面检测、本机强提醒警报与 MQTT 自动暂停，零服务端依赖。

## 核心特性
- **手机端独立全量配置**：内置「配置中心」支持打印机（机型/名称/IP/SN/访问码/端口）、视觉大模型（Gemini / OpenAI / 通义千问 / 豆包 / OpenRouter / 局域网 Ollama / 自定义，含巡检间隔、连续异常次数、置信度、自动暂停与自定义 Prompt）、本机警报与外部 Webhook（Bark / 飞书 / 钉钉 / 企业微信 / 自定义）全量配置。
- **局域网一键自动扫描**：通过 SSDP（UDP 2021/1990）自动发现同 Wi-Fi 下的拓竹打印机，一键填入 IP、SN 与机型，仅需补填 8 位局域网访问码。
- **与桌面版配置无缝互通**：支持导出/导入 JSON 配置，可直接粘贴桌面版 `data/config.json`。
- **双端持续守护**：
  - **Android**：内置前台服务守护（`dataSync` Foreground Service），状态栏常驻打印进度，锁屏与切后台持续巡检。
  - **iOS**：提供「桌边极暗守望模式」（OLED 纯黑低功耗防熄屏），避免 iOS 锁屏后系统挂起网络连接。

## 本地运行与打包

```bash
cd mobile

# 静态检查与单元测试
flutter analyze
flutter test

# 运行到已连接的 iOS / Android 真机或模拟器
flutter run

# 打包 Android APK
flutter build apk --release

# 打包 iOS（真机签名请在 Xcode 打开 mobile/ios/Runner.xcworkspace）
flutter build ios --release
```

## 注意事项
- **首次连接 iOS 真机**：系统会弹出「允许查找并连接到本地网络上的设备」，请务必选择**允许**，否则无法访问局域网打印机 `6000` 和 `8883` 端口。
- **支持机型**：当前首版原生支持 **A1 / A1 mini / P1P / P1S**（`6000` 端口 TLS JPEG 视频流 + `8883` MQTT 控制）。
- **自动暂停权限**：正常账号模式下即可实时看画面和 AI 报警；新版固件若需第三方下发局域网 MQTT `pause` 暂停指令，需在打印机上开启「仅局域网模式 + 开发者模式」。
