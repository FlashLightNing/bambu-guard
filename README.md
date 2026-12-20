# BambuGuard · 拓竹 3D 打印机开源 AI 炒面监控（桌面端 + 手机端）

轻量级、**零强制云订阅、开箱即用**的拓竹（Bambu Lab）局域网与远程 AI 炒面监控套件。同时提供：
- **桌面端**（macOS `.dmg` / Windows `.exe` / Docker）：适合家里有常开电脑或 NAS 的用户，支持实时画面、一键录屏、AI 定时巡检与一键开启离家远程隧道。
- **手机端**（iOS / Android Flutter 双端，位于 [`mobile/`](mobile/)）：适合**家里没有常开电脑**的用户，直接用手机完成局域网自动扫描与配置、实时监控、AI 炒面检测、本机高优报警与自动暂停；也支持扫码绑定家里桌面端，**离家切 5G 自动无感切到远程隧道**。

无需付费订阅，只需接入你自己的视觉大模型 API Key（或本地 Ollama 免费模型），即可实现不限时监控、异常推送与自动 MQTT 暂停打印。

---

## 核心特性
- **局域网直连，零 FFmpeg 依赖**：直连拓竹 A1 / A1 mini / P1P / P1S 本地摄像头端口（`6000`）与 MQTT 控制端口（`8883`）；桌面端同时支持 X1 / H2D（`322` RTSPS）。
- **手机端独立全量配置 + 局域网自动发现**：通过 SSDP 自动扫描同 Wi-Fi 下的拓竹打印机，自动填入 IP、SN 与机型；支持与桌面版 `config.json` 互相导入导出。
- **全主流视觉大模型 + 在线拉取模型列表**：支持 **Google Gemini / OpenAI / 通义千问 VL / 豆包视觉 / OpenRouter / 本地 Ollama / 任意 OpenAI 兼容接口**；各厂商 API Key 与模型独立记忆、互不覆盖，并支持一键调用官方 API 拉取可用模型下拉选择。
- **低成本 + 防误报**：
  - 默认仅在打印机处于 `RUNNING`（打印中）状态时定时巡检，空闲 0 消耗。
  - 支持「连续异常 N 次触发」（默认 2 次）与最低置信度阈值，避免单帧误报停机。
- **多渠道报警与自动停机**：手机本机高优先级警报、**Bark / 飞书 / 钉钉 / 企业微信 / 通用 Webhook** 推送、网页警报音、MQTT 自动暂停与一键箱体灯开关。
- **离家远程查看（一键出站隧道 + 扫码配对）**：
  - 桌面端内置 **Cloudflare Quick Tunnel**（免注册、免账号、0 服务器成本，自动按需下载 `cloudflared`），同时也支持自定义远程地址（FRP / Tailscale Funnel / 反代）。
  - 所有经外网隧道进入的请求强制校验 32 位 `X-BambuGuard-Token` 安全密钥；桌面端离线生成配对二维码，手机 App 扫码即可在**在家局域网 / 离家 5G 远程隧道**之间自动无感切换，不占用手机 VPN 槽位。
- **移动端持续守护**：Android 支持后台前台服务保活（状态栏常驻进度），iOS 提供 OLED 纯黑低功耗「桌边极暗守望模式」防熄屏断连。

---

## 快速开始

### 方式一：桌面版直接双击使用（推荐）
1. 前往 **Releases** 下载对应系统版本：
   - **macOS**：`BambuGuard-macOS-AppleSilicon.dmg`（拖进「应用程序」双击运行）
   - **Windows**：`BambuGuard-Windows.exe`（直接双击运行）
2. 在右侧面板展开 **「1. 打印机局域网接入」**（可点「使用指南」查看 IP/SN/访问码位置）与 **「2. 视觉大模型配置」**，填入信息后点 **「保存全部配置」**。
3. 如需离家远程查看，展开 **「4. 离家远程访问」** 点 **「启动隧道」**，用手机 App 扫码配对即可。

### 方式二：手机端（iOS / Android，无电脑直连或远程配对）
详细说明见 [`mobile/README.md`](mobile/README.md)：
```bash
cd mobile
flutter pub get
flutter run          # 直接运行到已连接的 iOS / Android 真机
flutter build apk --release
```
> iOS 真机编译请在 Xcode 打开 `mobile/ios/Runner.xcworkspace` 选择你自己的开发签名 Team。

### 方式三：源码运行 / Docker 部署 / 本地打包桌面版
```bash
# Python 直接运行（Web 控制台默认 http://127.0.0.1:8765）
python3 -m venv .venv && .venv/bin/pip install -r requirements.txt
.venv/bin/python run.py

# 或 Docker Compose（适合 NAS / 树莓派）
docker compose up -d --build

# 本地打包 macOS .app 与 .dmg
.venv/bin/pip install -r requirements-desktop.txt
bash build_mac.sh
```

---

## 隐私与安全说明
- 本仓库不包含任何 API Key、访问码、设备序列号或个人数据；运行时所有本地配置均保存在用户本机数据目录（桌面端为 `~/Library/Application Support/BambuGuard` 或 `data/`，手机端敏感凭证加密存于系统 Keychain / Keystore）。
- 正常登录拓竹官方账号即可实时看画面、录屏和 AI 炒面报警；新版固件若需第三方通过局域网 MQTT 下发自动暂停指令，需在打印机上开启「仅局域网模式 + 开发者模式」。

## License
[MIT](LICENSE)
