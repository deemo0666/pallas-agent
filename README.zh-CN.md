<h1 align="center">Pallas Agent</h1>

<p align="center">
  <b>iPhone、iPad 与 Mac 上的私人 AI 助理——在你已登录的 App、网页和真实电话里替你办琐事</b><br>
  <a href="https://pallas-agent.com/zh/">官网</a> · <a href="https://testflight.apple.com/join/73Pbt1su">加入 TestFlight 测试</a> · <a href="https://pallas-agent.com/download/mac">下载 Mac 版</a> · <a href="https://pallas-agent.com/downloads/Pallas-Phone-Control-Installer.zip">手机操控安装器（Mac）</a> · <a href="#开通手机操控">开通手机操控</a> · <a href="README.md">English</a>
</p>

**Pallas Agent**（[pallas-agent.com](https://pallas-agent.com/zh/)）是为 **iPhone、iPad 和 Mac** 打造的原生 Swift / SwiftUI 个人 AI 助理。每台设备上都有自己的 Pallas，你和它在同一个「主对话」里一天天聊下去，交给它的事都列在「任务」里。Pallas 可以[操作你已登录的 iPhone App](https://pallas-agent.com/zh/features/iphone-app-control)（不用交密码）、[替你拨打可随时真人接管的 AI 电话](https://pallas-agent.com/zh/features/ai-phone-calls)、[在内置浏览器里填表](https://pallas-agent.com/zh/features/ai-web-browser)、联动日历和快捷指令，或通过[多端端到端加密群聊](https://pallas-agent.com/zh/features/multi-device-ai)让 iPhone、iPad 和 Mac 互相派活、回传文件。

执行过程、已登录 App 状态、长期记忆和授权文件都留在你自己的设备上；模型推理从设备直连你选择的 AI 服务（支持 ChatGPT 登录、DeepSeek 登录或任意 OpenAI 兼容 API），内置移动端适配的 [DeepSeek Harness](https://github.com/deepseek-ai/deepseek-harness) 引擎。

- **文档与对比：**[对比云端 Agent](https://pallas-agent.com/zh/compare/pallas-vs-cloud-agents) · [对比苹果快捷指令与 Siri](https://pallas-agent.com/zh/compare/pallas-vs-apple-shortcuts) · [对比 Open Minis](https://pallas-agent.com/zh/compare/pallas-vs-open-minis) · [安全与隐私架构](https://pallas-agent.com/zh/features/safety-and-privacy) · [真实场景实测](https://pallas-agent.com/zh/use-cases/)

**0.5.4** · 2026-12-01 · iOS 18+

<p align="center">
  <img src="assets/pallas-front.webp" width="900" alt="正面端坐在雪山前的兔狲">
</p>

## 开始使用

通过 TestFlight 安装主 App 后，登录 ChatGPT 或 DeepSeek，或添加 OpenAI 兼容接口。打开就是和 Pallas 的「主对话」，随时可以在输入框切换模型。[AI 打电话](#ai-打电话)需要单独配置云号码和 API Key。[手机操控](#开通手机操控)可以在 iOS 27 的手机上直接开通，iOS 18–26 用 Mac 安装器装。

## 主要功能

### AI 打电话

> 「帮我打给这家餐厅，订周五晚上两个人的位子。」

<img src="assets/ai-phone-calls.webp" width="360" alt="像素兔狲把手机举到耳边打电话">

Pallas 用你的 Twilio 云号码拨出真实的电话，由语音 AI 和对方沟通。默认在拨号前给你看打给谁、号码和要办的事。通话中有实时字幕，你可以旁听、用 iPhone 麦克风接管、交还给 AI 或挂断。遇到需要你决定的事，Pallas 会在 App 里问你。挂断后 Pallas 会用录音重新转写一遍，字幕更准；你可以回放录音、对照字幕看结果。

<img src="assets/screenshot-call.jpg" width="300" alt="通话界面：你在旁听，Pallas 替你向 Bella Vista Trattoria 订位">

在「设置 → 能力 → AI 打电话」配置支持外呼的 Twilio 号码和 OpenAI API Key，然后在本机对话里交代电话要办的事。

### 主对话和任务

<p>
  <img src="assets/screenshot-main-chat.jpg" width="280" alt="主对话：Pallas 为纪念日晚餐推荐三家安静的素食餐厅">
  <img src="assets/screenshot-about-you.jpg" width="280" alt="Pallas 的主页里「关于你」这份记忆">
</p>

「主对话」一天天接着聊。聊得太长时，Pallas 会开一段新的，把摘要和没做完的事带过去。想聊别的就开「旁聊」，不想让 Pallas 记住就开「无痕旁聊」，聊出结果后用「带回主对话」带回来。

「任务」列出 Pallas 正在做的事和等你处理的事。需要你批准的步骤，在通知里就能直接批准。

「Pallas 的主页」能看到它正在做什么、每天做了什么、你做过的决定，以及它的两份记忆：「关于你」和「笔记」。在你发的消息上点「别记这段」，这段就不进记忆。

### 多台 iPhone、iPad 和 Mac 一起工作

> 「让书房的 iPad 清理这份报名表，再用我的 Mac 把这段视频转成 MP4，结果都传回来。」

<img src="assets/device-link.webp" width="360" alt="像素兔狲把 iPhone、iPad 和 Mac 连在一起">

- 在**多台 iPhone 和 iPad** 上打开 Pallas。在一台设备的「我的设备」里点「显示本机二维码」，另一台点「扫码连接」。配对后可直接互传文件。交给另一台设备的任务会在那台设备的新对话里运行，接收端需要打开 Pallas 并开启本机引擎。
- 要加入 **Mac**，在 Mac 上运行装有 Pallas 配对插件的 `dsh web`，从插件页生成二维码，再到 iPhone 或 iPad 的「我的设备」扫码。Mac 可以接手任务和附件，你可以在发起任务的设备上查看执行进度。[Pallas iPhone DSH 插件](https://github.com/deemo0666/pallas-iphone-dsh-plugin)
- 配对了 Mac 之后，可以用**群聊**把几台设备放进同一个对话：在抽屉「群聊」旁点 **+**，拉设备进群，@ 哪台就把任务交给哪台。每台设备用自己的 Pallas 去做，答复和文件回到群里。

「我的设备」会发现同一局域网里的设备。跨网络时，可以让已配对的设备加入同一个 Tailscale 网络。

### 日历、提醒事项和定时任务

授权后，Pallas 可以直接查日历和通讯录，创建活动和提醒事项，准备短信或邮件草稿，或者运行你已有的快捷指令。

可以把重复的工作设成定时任务。配上快捷指令的自动化，锁屏时也能准点开始；不配的话，到点后系统可发通知，iOS 允许时在后台运行。需要操作屏幕的任务等你打开 Pallas 再做。你可以查看运行记录，并编辑任务的「做法备注」供下次执行参考。

<img src="assets/screenshot-schedule.jpg" width="300" alt="每天早上的消息：天气加一条提醒，先手动运行一次预览">

### 替你上网办事

> 「在这家店的网站上找到退货表，按我上一笔订单填好。」

Pallas 在内置浏览器里打开网页、点按、填表并提交，你可以在对话里看到实时画面。想自己做某一步就点「接管」，做完点「交还给 Pallas」。遇到登录页由你自己登录，自动填充会提供你存过的密码。

### 操作手机上的 App

> 「在备忘录新建一条『周五清单』，写上『下午三点取快递』。」

<img src="assets/phone-control.webp" width="360" alt="兔狲伸爪点按手机上的备忘录">

Pallas 在设备上看屏幕、点按、滑动和输入，操作后再读屏核对。支持读图的模型可以看截屏，文字模型可以读设备上识别的文字和位置。执行器能逐步检查一段操作计划，检测到画面变化时请模型重新观察。

默认在打开 App、发送、删除或付款等关键步骤前请求确认。切回 Pallas 或锁屏即可停下操控。装好后可以拔线使用，已在 iPhone 17 Pro 的 iOS 27 上用蜂窝网络验证。

#### 开通手机操控

手机操控是 TestFlight 版里的可选功能，要另外装一个操控组件。两种装法：

- **在手机上开通**（iOS / iPadOS 27 或更新版本）：在 Pallas Agent 里打开「设置 › 能力 › 手机操控」，点「安装插件」，再点「开始开通」。输入框上方的卡片会一步步带你做：允许本地网络和 VPN，在设置里配对，登录免费 Apple 账号，信任开发者。开发者模式从没开过的话，前面要多几步，中间手机会重启一次。之后续期自动完成。插件源码在 [pallas-phone-control](https://github.com/deemo0666/pallas-phone-control)。
- **用 Mac 安装器**（iOS / iPadOS 18–26，或者更想用电脑装；测试版）：在 Mac（macOS 13 或更新版本）上[下载 Pallas 手机操控安装器](https://pallas-agent.com/downloads/Pallas-Phone-Control-Installer.zip)，解压后打开，用数据线连上装好 TestFlight 版 Pallas Agent 的手机，点「安装手机操控」，按窗口提示打开开发者模式、登录 Apple 账号，装好后在手机「设置 › 通用 › VPN 与设备管理」里信任开发者。免费账号的签名 7 天到期，到期前接回 Mac 再装一次。安装器还没用真实免费账号完整验收过。

装好后在「设置 › 能力 › 手机操控」点「试一下手机操控」，确认计算器测试通过。已经在用电脑上 DSH Web 的，也可以用 Pallas iPhone 操控插件经 USB 安装组件，见[插件的 USB 安装说明](https://github.com/deemo0666/pallas-iphone-dsh-plugin/blob/main/README.zh-CN.md#给-iphone-安装-runner)。

### 在手机上跑代码和处理文件

<img src="assets/local-terminal.webp" width="360" alt="兔狲敲着键盘，在手机终端运行命令">

本机引擎第一次调用 bash 时，会启动一台 arm64 Linux 虚拟机并挂载工作区。虚拟机通过 QEMU 解释执行，之后可从快照恢复。bash、Python、Node.js、npm、curl、git 和 ripgrep 开箱即用，还预装了 pandas、NumPy、Matplotlib、DuckDB、PyArrow 和 Polars，可以跑脚本、清理 Excel 表格或生成文档。

工作区、附件和产物保存在 App 中。你也可以授权 Pallas 读写和搜索其他文件夹。DSH 插件可从 npm 安装或从电脑导入，技能可从 GitHub 链接或本地安装包导入。

### 回复里的图表和小应用

<img src="assets/screenshot-chart.jpg" width="300" alt="一条回复：美国一年油价的折线图，附带数据来源的 CSV 文件">

回复里可以直接画图表和示意图，支持 Mermaid 和数学公式；Pallas 还能在回复里做一个可以点的小应用。「资料库」把所有对话的「成果」收在一起，文件和小应用都能直接打开预览。

### 连接远程 DSH 主机

从「我的设备」切换到运行 `dsh web` 的电脑后，整段对话和工具都在远程主机上运行。你也可以在「我的设备 → 高级 → 使用主机地址连接」里填写手机能访问的 DSH Web 地址和启动链接里的 token，或通过 SSH 打开远程终端。

电脑端装有桌面操控工具时，可以在远程对话里操作电脑上的 App。[open-computer-use](https://github.com/iFurySt/open-computer-use)

## 一条消息，三件事

<p align="center">
  <a href="assets/pallas-demo.mp4"><img src="assets/pallas-demo-preview.gif" width="270" alt="Pallas Agent 演示：一条消息完成建日历、清洗报名表、在 Mac 上生成简报"></a><br>
  <a href="assets/pallas-demo.mp4">▶ 看完整视频（42 秒，有声）</a>
</p>

1. Pallas 从活动海报里读出时间和地点，在系统日历创建活动并设好提前一小时提醒。
2. 在手机上跑 Python 清洗 29 行报名数据，去掉重复、标出缺邮箱的人，生成 CSV 和报名统计。
3. 在配对的 Mac 上找到最新安装包，生成活动简报网页并传回手机。

演示通过 5G 完成。实际用时约 6 分半，三份产物都回到了手机上。

## 其他功能

- **历史搜索**可以找回以前聊过的事。
- **聊天**支持流式输出、展开思考和工具过程、查看子代理对话。可以「选择文字」或「引用」消息的一部分，图片和视频能存到照片，附件不限大小。会话可置顶、分文件夹或归档，iPad 支持分栏。API Key 保存在系统钥匙串中。
- **权限**：「设置 › 权限」里一个档位决定 Pallas 什么时候先问你；「全自动」让一个对话不再询问。
- **插件**从一个「添加插件」入口安装，也可以逛「插件市场」。
- **存储空间**页面能看到 App 里什么占了空间，并清理掉。
- **Siri、快捷指令和小组件**可以打开对话或发起任务。iOS 26 起支持按住说话和后台持续回复。
- **分享与回放**支持导出文字、图片、Markdown 和离线 HTML，也可生成加密分享链接，或把回放带进新对话继续聊。
- **操作复盘**正在开发版里测试。录屏时采集屏幕文字，结束后可在新对话里回顾你做了什么、哪里卡住了。

## 相关仓库

- TestFlight 版 Linux 虚拟机的对应源码，包括 Linux 内核、QEMU 补丁和客户机组件。[Pallas VM](https://github.com/deemo0666/pallas-vm)
- Pallas 内置引擎的上游，提供 `dsh` 命令和 DSH Web 主机。[DeepSeek Harness（DSH）](https://github.com/deepseek-ai/deepseek-harness)
- 在 DSH Web 里为电脑提供扫码配对、iPhone 操控和 USB 安装入口。[Pallas iPhone DSH 插件](https://github.com/deemo0666/pallas-iphone-dsh-plugin)
- 负责在 iPhone 上读屏、点按和输入的配套执行器，以及 macOS 安装工具包。[Pallas iPhone Runner](https://github.com/deemo0666/pallas-iphone-runner)

## 反馈

欢迎在 [Issues](../../issues) 里提问题和建议。

## 版权与许可

Copyright © 2026 deemo0666。

本仓库的源代码采用 [Apache License 2.0](LICENSE)。项目名称、App 图标和 logo、兔狲插画以及 `assets/` 里的视频和图片仅供指称或链接本项目。分发自己的版本时，请使用自己的名称和图标。完整条款见 [NOTICE](NOTICE)。

第三方组件各自沿用其许可证，详见 `App/ThirdPartyLicenses.txt` 和 App 内「设置 › 关于」。

Pallas Agent（[pallas-agent.com](https://pallas-agent.com/zh/)，`deemo0666/pallas-agent`）是独立的苹果生态个人助理项目，与 DeepSeek、VinkuraAI 的 Pallas-agent 或 Pallas Chat 无隶属关系。
