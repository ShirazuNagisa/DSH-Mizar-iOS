<div align="center">

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="DSH-Mizar/Assets.xcassets/AppIcon.appiconset/AppIcon-1024-dark.png">
  <img src="DSH-Mizar/Assets.xcassets/AppIcon.appiconset/AppIcon-1024.png" width="116" alt="DSH-Mizar App Icon">
</picture>

# DSH-Mizar

### 把电脑上干活的 Agent 装进口袋：看进度、发指令、替它拍板。

<sub>SwiftUI 原生构建 · 为 iOS / iPadOS 26+ Liquid Glass 与 120Hz ProMotion 深度打磨</sub>

<p>
  <a href="https://apps.apple.com/app/dsh-mizar/id6822806461"><img alt="Download on the App Store" src="https://img.shields.io/badge/App_Store-下载_DSH--Mizar-0071E3?style=for-the-badge&logo=apple&logoColor=white"></a>
</p>

<p>
  <img alt="iOS 26+" src="https://img.shields.io/badge/iOS-26%2B-1C2033?style=flat-square&logo=apple&logoColor=white">
  <img alt="iPadOS 26+" src="https://img.shields.io/badge/iPadOS-26%2B-1C2033?style=flat-square&logo=apple&logoColor=white">
  <img alt="Liquid Glass" src="https://img.shields.io/badge/UI-Liquid_Glass-4D6BFE?style=flat-square">
  <a href="LICENSE"><img alt="GPL-3.0" src="https://img.shields.io/badge/License-GPL--3.0-4D6BFE?style=flat-square"></a>
  <a href="https://github.com/ShirazuNagisa/DSH-Mizar-iOS/stargazers"><img alt="GitHub Stars" src="https://img.shields.io/github/stars/ShirazuNagisa/DSH-Mizar-iOS?style=flat-square&logo=github&label=Stars&color=4D6BFE"></a>
</p>

[界面美学](#showcase) · [三步上手](#start) · [核心能力](#features) · [连接架构](#link) · [锁屏与本地 Agent](#platform) · [账户与隐私](#account) · [生态仓库](#repos) · [开发指南](#dev)

<sub>简体中文 · <a href="README.en.md">English</a></sub>

</div>

<br>

<table align="center">
  <tr>
    <td align="center" width="33%">
      <picture>
        <source media="(prefers-color-scheme: dark)" srcset="media/home-dark.png">
        <img src="media/home-light.png" width="248" alt="DSH-Mizar 主页仪表盘：运行中任务、近 3 个月 Token 热力图、24 小时活跃节律与常用模型">
      </picture>
    </td>
    <td align="center" width="33%">
      <picture>
        <source media="(prefers-color-scheme: dark)" srcset="media/conversation-dark.png">
        <img src="media/conversation-light.png" width="248" alt="DSH-Mizar 主会话流：Markdown 排版、代码块、交付文件卡片与同心圆角液态玻璃输入舱">
      </picture>
    </td>
    <td align="center" width="33%">
      <picture>
        <source media="(prefers-color-scheme: dark)" srcset="media/sidebar-dark.png">
        <img src="media/sidebar-light.png" width="248" alt="DSH-Mizar 液态玻璃侧边栏：多工作区折叠列表、连接延迟与余额胶囊以及右侧收拢会话卡">
      </picture>
    </td>
  </tr>
  <tr>
    <td align="center"><b>主页与数据洞察</b><br><sub>实时任务 · 热力图 · 24h 节律与模型占比</sub></td>
    <td align="center"><b>对话流与液态玻璃输入舱</b><br><sub>局部划词 · 代码与交付物 · 同心圆角胶囊</sub></td>
    <td align="center"><b>侧边栏与工作区导航</b><br><sub>多工作区切换 · 延迟/余额胶囊 · 卡片景深收拢</sub></td>
  </tr>
</table>

<p align="center"><sub>上图会自动跟随你的 GitHub 浅色 / 深色主题切换。</sub></p>

<br>

<a id="showcase"></a>

## 界面美学与交互

DSH-Mizar 以 **Apple Design** 为默认视觉语言，围绕 **iOS 26+ Liquid Glass** 材质、严格同心圆角几何与 **120Hz ProMotion** 流畅动效从头打磨；同时在「外观」设置中保留了 **经典布局** 供对话页与侧边栏随时切回。

### 输入舱原地形变、审批决策与文件直读

<table align="center">
  <tr>
    <td align="center" width="33%">
      <picture>
        <source media="(prefers-color-scheme: dark)" srcset="media/composer-morph-dark.png">
        <img src="media/composer-morph-light.png" width="248" alt="液态玻璃输入舱原地形变：模型与推理强度调节卡在键盘上方原位展开">
      </picture>
    </td>
    <td align="center" width="33%">
      <picture>
        <source media="(prefers-color-scheme: dark)" srcset="media/approval-dark.png">
        <img src="media/approval-light.png" width="248" alt="停靠式审批卡片：多张待办叠放展示，拒绝或允许一次触手可及">
      </picture>
    </td>
    <td align="center" width="33%">
      <picture>
        <source media="(prefers-color-scheme: dark)" srcset="media/preview-dark.png">
        <img src="media/preview-light.png" width="248" alt="交付文档原生预览页：Markdown 表格、代码块与列表清晰排版并支持分享">
      </picture>
    </td>
  </tr>
  <tr>
    <td align="center"><b>悬浮控制栏与原地形变</b><br><sub>模型、推理强度、上下文与提示词增强<br>均从按键原位平滑展开，不跳全屏</sub></td>
    <td align="center"><b>停靠式审批与提问</b><br><sub>风险操作与方案抉择一次一张停在输入舱上方<br>支持叠卡切换，锁屏同样可批</sub></td>
    <td align="center"><b>交付文件原生预览</b><br><sub>Markdown、PDF、Word、图片与 12 种源码<br>应用内直读划词，无需跳转</sub></td>
  </tr>
</table>

<br>

### 浅色与深色 · Apple Design 设置与交互微动画

设置页采用原生分组目录与底部悬浮液态玻璃搜索框，并在各个配置页面内置 **8 组原生交互微动画**，直观呈现风格切换、手势滑动与发送偏好，一目了然。

<table align="center">
  <tr>
    <td align="center" width="25%"><img src="media/settings-light.png" width="192" alt="Apple Design 设置页（浅色模式）：账户卡片、四组彩色徽标目录与底部液态玻璃搜索框"></td>
    <td align="center" width="25%"><img src="media/settings-dark.png" width="192" alt="Apple Design 设置页（深色模式）：深邃 OLED 背景与液态玻璃层次"></td>
    <td align="center" width="25%"><img src="media/appearance-light.png" width="192" alt="外观设置（浅色模式）：Apple Design 与经典双风格动态预览、主题与五套强调色"></td>
    <td align="center" width="25%"><img src="media/appearance-dark.png" width="192" alt="外观设置（深色模式）：双界面语言微动画与深色强调色预览"></td>
  </tr>
  <tr>
    <td align="center" colspan="2"><sub><b>设置目录（浅色 / 深色）</b> · 彩色原生分组 · 底部液态玻璃搜索胶囊</sub></td>
    <td align="center" colspan="2"><sub><b>外观与微动画（浅色 / 深色）</b> · Apple Design / 经典实时对比 · 5 套强调色</sub></td>
  </tr>
</table>

<br>

### iPadOS 原生多栏工作台

在 iPad 上自动展开大屏工作流：左侧完整对话流与浮动液态玻璃控制栏，右侧常驻 **轮次时间线 / 子代理 / 会话信息** 三段抽屉，长会话跳转如桌面般从容；收起侧栏时则化作边缘刻度条，按住上下滑动快速定位。

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="media/ipad-dark.png">
    <img src="media/ipad-light.png" width="760" alt="iPadOS 横屏多栏界面：左侧富文本对话与液态玻璃输入舱，右侧轮次时间线与耗时进度">
  </picture>
</p>

<br>

<a id="start"></a>

## 获取与三步上手

> **手机是遥控器，不是本体。** 真正执行代码与工具调用的是你电脑上的 Agent（经由桌面宿主 AGI Mizar），手机负责随时掌控进度、追加指示与拍板审批。

**立即安装：**
- **App Store（推荐）**：[**下载 DSH-Mizar**](https://apps.apple.com/app/dsh-mizar/id6822806461)（需要 iOS / iPadOS 26 及以上）
- **电脑端宿主**：在 macOS 或 Windows 安装 [**AGI Mizar**](https://github.com/ShirazuNagisa/AGI-Mizar)，装上 `dsh-mizar` 插件并重启 DSH
- **抢先测试版（可选）**：[TestFlight 公测通道](https://testflight.apple.com/join/MyaqdT1z) · 想自行编译请看 [开发指南](#dev)

<table>
  <tr>
    <td valign="top" width="33%">
      <b>① 准备电脑宿主</b><br><br>
      <sub>安装 <a href="https://github.com/ShirazuNagisa/AGI-Mizar">AGI Mizar</a> 桌面端，在插件面板装好 <code>dsh-mizar</code> 并重启 DSH。</sub>
    </td>
    <td valign="top" width="33%">
      <b>② 登录同一账户</b><br><br>
      <sub>在电脑与手机上使用同一账户登录（支持邮箱、GitHub 或 Apple 登录）。</sub>
    </td>
    <td valign="top" width="33%">
      <b>③ 点选电脑即连</b><br><br>
      <sub>打开手机 App，在线电脑会自动出现在列表中，轻点即刻连通。</sub>
    </td>
  </tr>
</table>

- **零配置直达**：无需手填 Token、IP 地址或扫码；首次启动仅按需申请「通知」与「本地网络」两项权限。
- **自建服务器模式**：在「设置 → 服务器」切换至自建并填写地址，无需注册账户，从服务器列表选中电脑后输入配对码即可。
- **内置离线演示**：暂无电脑或账户时，也能直接在应用内体验完整的提问、审批与文件交付流程。

<br>

<a id="features"></a>

## 核心能力

<table>
  <tr>
    <td valign="top" width="50%">
      <b>📊 主页数据洞察</b><br>
      <sub>3M / 6M / 1Y 可滑动 Token 热力图（单次 Canvas Metal 绘制）、24 小时活跃节律、Top 3 常用模型占比、连续活跃天数、正在运行任务卡片与悬浮「+ 新建会话」入口。</sub>
    </td>
    <td valign="top" width="50%">
      <b>💬 沉浸对话流与局部划词</b><br>
      <sub>一轮只回一趟精炼总结（节省中继流量），新总结逐字流出；支持原生局部拖选复制、代码块与表格排版、会话分支、以及轮次时间线快速定位。</sub>
    </td>
  </tr>
  <tr>
    <td valign="top" width="50%">
      <b>✨ 液态玻璃输入舱与语音听写</b><br>
      <sub>静默态收敛为 44 pt 同心圆角单行胶囊，支持长按语音输入与长文本静默滚动；拉起键盘自动浮出右对齐控制栏（模型/推理强度、上下文压缩、权限预设、提示词增强、命令与技能搜索）。</sub>
    </td>
    <td valign="top" width="50%">
      <b>✋ 停靠审批与运行中插话</b><br>
      <sub>审批与提问卡停靠在输入舱上方，支持多卡叠放；回合进行中发出的消息默认排队在结束后自动发送，也可一键「立即引导」或直接打断当前回合。</sub>
    </td>
  </tr>
  <tr>
    <td valign="top" width="50%">
      <b>📄 交付预览与分块附件</b><br>
      <sub>直读 Markdown、PDF、Word、PNG/JPG 与 12 种常见源码（C/C++/Java/Python/Swift/Kotlin/HTML/CSS/JS/TS/JSON/XML，首 1 MB）；照片与文件通过 WebSocket 128 KiB 分块上传并在本机预检超限。</sub>
    </td>
    <td valign="top" width="50%">
      <b>⚡ 离线可读与双风格并存</b><br>
      <sub>会话历史、标题、模型与上下文用量本地持久化，断网照常翻阅且读取失败绝不抹除既有画面；支持 120Hz ProMotion 与「减弱动态效果」，对话页与侧边栏可随时切换 Apple Design / 经典风格。</sub>
    </td>
  </tr>
</table>

<details>
<summary><b>展开查看细节机制与交互设计</b></summary>

<br>

- **极省流量的摘要传输**：每轮结尾呈现「已完成，用时 xx 分 xx 秒」，运行中呈现「深度求索中，用时 xx 分 xx 秒」；冗长的逐条工具叙述默认留在电脑端，仅同步最终摘要与交付物，显著降低移动网络与中继流量消耗。
- **多 Agent 与多工作区**：支持 DSH、Claude Code、Codex、OpenCode、Grok 等多引擎切换与品牌标识区分；侧边栏按工作区分组，长按会话可复制 ID 或由电脑端安全归档（运行中会话不会被静默强杀）。
- **稳健的投影刷新**：标题、模型与上下文用量各自独立投影，单次读取失败不会清空屏幕上已渲染的数值；整页读失败保留上次快照并提供右上角一键重试。
- **原位连接与余额小窗**：点击侧栏底部连接胶囊可实时观测连接路由、在线时长、延迟折线与轮询状态（仅开窗时测延迟）；支持查看 DeepSeek 官方余额。
- **克制触感与无障碍**：独立开关统一管理全局触感反馈；开启系统「减弱动态效果」后，所有形变与打字动画均自动降级为柔和的原地淡入淡出。

</details>

<br>

<a id="link"></a>

## 连接架构：局域网直连 · 官方中继 · 自建服务器

```mermaid
flowchart LR
  P["iPhone / iPad"] ---|"同一局域网（优先直连）"| M["电脑 · AGI Mizar + DSH"]
  P ---|"异地 / 移动网络"| R["官方或自建中继"] --- M
```

- **局域网优先（可选）**：在「设置 → 传输 → 局域网优先」开启后，手动刷新或回到前台时会自动探测同网段主机，严格校验 **Host ID 一致** 后无感切至直连，绝不误连他人设备。
- **自建中继无限制**：中继端 [DSH-Mizar-Relay](https://github.com/ShirazuNagisa/DSH-Mizar-Relay) 完全开源，部署后在首次引导或「设置 → 服务器」填入地址即可使用。

| 维度 | 局域网直连 | 官方中继（免费） | 官方中继（付费） | 自建中继 |
|---|---|---|---|---|
| **轮询频率（运行中）** | **3 秒** | 10 秒 | 10 秒 | 10 秒 |
| **每日中继流量额度** | 无限制 | 500 MiB / 天 | 5 GiB / 天 | 由你掌控 |
| **附件上传与全量细节** | **完全免费** | 需付费或切局域网 | 完整支持 | **完全免费** |
| **是否需要账户** | 不需要 | 需要 | 需要 | 不需要 |

**断线精准定位**：侧栏顶部连接条用动态点阵串起「手机 →（中继）→ 电脑」。连通时点阵从左向右流动；任一段异常，红叉精准落在故障跳上：

| 红叉位置 | 故障含义 |
|---|---|
| **中继左段** | 手机无法抵达中继（无网络、DNS 失败、超时、连接被拒或 5xx） |
| **中继右段** | 中继可达，但你的电脑未在线（依据 HTTP `404` 状态码判定） |
| **直连正中** | 局域网 / Tailnet / P2P 链路中断 |
| **电脑左侧** | 网络畅通，但电脑拒绝了当前设备（鉴权失效或设备已撤销） |

<br>

<a id="platform"></a>

## 锁屏、灵动岛与本地 Agent

### 锁屏与灵动岛（Live Activities）

- 会话运行期间自动登上锁屏与灵动岛，右侧计时由系统原生驱动，不耗电轮询；支持同时展示**多台电脑上的多条运行中会话**，轻点卡片直达对应会话，锁屏上可直接点「允许 / 拒绝」。
- 会话结束时自动收起：App 在前台由本地收起；App 在后台休眠时，电脑通过活动推送令牌通知服务端自动结束，时钟绝不空转。
- **诚实的系统边界**：受限于 iOS 机制，未打开过 App 时后台无法凭空新建实时活动（push-to-start 将在后续版本补齐）；打开一次 App 后即可在后台持续更新与自动结束。

### 本地 Agent（实验性）

身边没有电脑时，手机本身就是宿主：内置与桌面端**逐字节同源**的 TypeScript 内核（`LocalKernel/`，运行于 JavaScriptCore），复用完全相同的 Mizar 协议 v1 与交互界面。

- **入口与模型**：左上角「Agent 选择」第一行即「本地 Agent（实验性）」；在「设置 → 本地 Agent」填写 OpenAI 兼容 API 地址与 Key（仅存本机钥匙串），一键测试连通性并拉取模型列表。
- **本地工作区**：位于「文件」App → 我的 iPhone → `DSH-Mizar` → `LocalAgent/`，每个子文件夹对应一个工作区，Agent 写出的文件可直接用系统文件 App 查看与导出。
- **运行边界**：受 iOS 后台挂起限制，本地 Agent 仅在前台运行时工作（锁屏或切出后内核暂停，历史完整保留）；当前本地模式自动隐藏附件上传、交付预览、分支会话、子代理、实时活动与 DeepSeek 余额。

<br>

<a id="account"></a>

## 账户、订阅与隐私

- **开源免费，付费仅用于服务器成本**：应用本体开源免费；不登录账户照常使用局域网直连、自建服务器与全部本地交互。付费订阅（App Store 自动续期，价格以商店 `displayPrice` 为准，或通过邀请码兑换叠加）仅用于覆盖官方中继服务器带宽，提供更高每日流量额度以及中继下的附件上传与全量细节。
- **稳健离线降级**：账户服务器不可达时保留本地缓存资料并清晰提示，不会误判为退出登录；邮箱账户支持在 App 内查看登录设备（上限两台）、退出或彻底注销账户。
- **数据最小化与零追踪**：
  - 对话正文与附件**永不经过账户服务器**，仅在手机与你的电脑间端到端配对传输；中继只转发 WebSocket 帧，不落盘任何对话内容。
  - 无统计 SDK、无广告 SDK、无第三方追踪；刻意不申请系统相册权限（`PhotosPicker` 仅读取你单次选中的图片，`Info.plist` 不含 `NSPhotoLibraryUsageDescription`）。
  - 账户凭据以 scrypt 哈希存储于 `dshmizar-1.shirazu-nagisa.com`；中继仅按匿名/Token 哈希保留 90 天字节计数用于配额计量；订阅交易由中继校验后记录到期时间，App 不接触支付方式也不留存收据。

完整法律条款：[隐私政策](https://dsh-mizar.shirazu-nagisa.com/privacy/) · [用户协议](https://dsh-mizar.shirazu-nagisa.com/terms/)

<br>

<a id="repos"></a>

## 相关仓库

| 仓库 | 定位 |
|---|---|
| [**AGI Mizar**](https://github.com/ShirazuNagisa/AGI-Mizar) | 电脑侧宿主：配对管理、中继隧道、推送与协议核心（**先装它**） |
| [**DSH-Mizar**](https://github.com/ShirazuNagisa/DSH-Mizar) | DSH 插件：将本机 DSH 进程接入 AGI Mizar |
| [**DSH-Mizar-Relay**](https://github.com/ShirazuNagisa/DSH-Mizar-Relay) | 开源中继服务器，支持一键自建 |
| [**Mizarllm**](https://github.com/ShirazuNagisa/Mizarllm) | 桌面端可选的回合完成判官模型 |
| **本仓库（DSH-Mizar-iOS）** | iOS / iPadOS 原生客户端 |

<br>

<a id="dev"></a>

<details>
<summary><b>🛠 开发者指南：编译、测试、截屏与打包</b></summary>

<br>

需要 **Xcode 26+** 与 **iOS / iPadOS 26+** SDK。

```sh
git clone git@github.com:ShirazuNagisa/DSH-Mizar-iOS.git
cd DSH-Mizar-iOS
npm install                      # 仅安装 ws 供模拟主机使用；App 本体零第三方依赖
scripts/ios.sh run               # 编译并启动模拟器
```

装到真机：用 Xcode 打开 `DSH-Mizar.xcodeproj`，在 **Signing & Capabilities** 选择你的开发者团队；如需推送请为 App ID 开启 **Push Notifications**（详见 [`docs/testflight.md`](docs/testflight.md)）。

### 测试与验证

```sh
scripts/swift.sh test            # MizarKit 协议层单元测试（原生跑在 Mac 上，秒级）
scripts/test-select.sh           # 按 diff 自动选择受影响测试（--dry-run 仅预览）
scripts/pre-merge.sh             # 本地门禁：内核校验 + 单元测试 + 快照测试
scripts/ios.sh test-fast "iPhone 18 Pro" -only-testing:DSH-MizarUITests/AppFlowLaunchTests
```

- 快照套件（`DSH-Mizar-Snapshots`）基于 `ImageRenderer` 亚秒级渲染比对，仅在 `MIZAR_SNAPSHOT_RECORD=1` 时重录，详见 [`docs/snapshots.md`](docs/snapshots.md)。
- UI 测试由 `scripts/ios.sh` 自动拉起并清理隔离端口的 `scripts/mock-host.mjs`；请勿并发运行两个 `xcodebuild test`。

### 复现 README 展示截图

README 中的浅色 / 深色与 iPad 展示图均由 `ScreenshotTour` 对接模拟主机的 `showcase=1` 夹具自动拍摄：

```sh
# iPhone（分别切换 appearance 为 light / dark，并设置对应后缀）
TEST_RUNNER_MIZAR_SHOTS=/tmp/shots TEST_RUNNER_MIZAR_SHOT_SUFFIX=-light \
  scripts/ios.sh test-fast "iPhone 18 Pro" \
  -only-testing:DSH-MizarUITests/ScreenshotTour/testReadmeShowcasePhone

# iPad 横屏多栏
TEST_RUNNER_MIZAR_SHOTS=/tmp/shots TEST_RUNNER_MIZAR_SHOT_SUFFIX=-light \
  scripts/ios.sh test-fast "iPad Pro 13-inch (M5)" \
  -only-testing:DSH-MizarUITests/ScreenshotTour/testReadmeShowcasePad
```

### 打包发布

```sh
scripts/release.sh export        # 导出 .ipa
scripts/release.sh upload        # 上传至 App Store Connect
```

签名需要付费 Apple 开发者账号（可用 `MIZAR_TEAM_ID` 覆盖），详见 [`docs/testflight.md`](docs/testflight.md)。

### 目录结构

| 目录 | 说明 |
|---|---|
| `DSH-Mizar/` | App 本体：Apple Design / Classic 视图、AppModel、权限与推送 |
| `MizarKit/` | 协议层：连接、帧编解码、会话模型与离线缓存 |
| `LocalKernel/` | 本地 Agent 的 TypeScript 内核（运行于 JavaScriptCore） |
| `DSH-Mizar-LiveActivity/` | Widget Extension：锁屏与灵动岛实时活动 |
| `DSH-MizarTests/` | 单元与快照测试（不启动模拟器 App） |
| `DSH-MizarUITests/` | XCUITest 套件与 `ScreenshotTour` |
| `protocol/fixtures/` | 真主机录制的协议 Golden Frames，与桌面端共享 |
| `media/` | README 展示截图（浅色 / 深色 / iPad） |
| `scripts/` | 编译、测试、模拟主机、打包与门禁脚本 |

**CI**（[`.github/workflows/ci.yml`](.github/workflows/ci.yml)）在每个 PR 上自动执行内核校验、单元测试与快照套件；添加 `ui` 标签后运行 UI 套件。协议规范详见桌面端 [`docs/protocol-v1.md`](https://github.com/ShirazuNagisa/AGI-Mizar/blob/main/docs/protocol-v1.md)。

</details>

<br>

<a id="license"></a>

## 许可协议

本项目以 **GNU General Public License v3.0**（GPLv3，SPDX：`GPL-3.0-only`）开源发布，全文见 [LICENSE](LICENSE)。

另附一条 **App Store 额外许可**（GPLv3 第 7 条）：允许通过 Apple App Store / TestFlight 分发本程序及其衍生作品，以化解 GPLv3 与商店条款、DRM 以及第 6 条「安装信息」要求之间的冲突；完整对应源码仍须按 GPLv3 提供。全文见 [LICENSE-EXCEPTION](LICENSE-EXCEPTION)。
