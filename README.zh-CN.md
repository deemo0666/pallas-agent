<h1 align="center">Pallas Agent</h1>

<p align="center">
  <b>iPhone、iPad 与 Mac 上的私人 AI 助理——在你已登录的 App、网页、真实电话与多台设备之间替你办事</b><br>
  <a href="https://pallas-agent.com/zh/">官网</a> · <a href="https://testflight.apple.com/join/73Pbt1su">加入 TestFlight 测试</a> · <a href="https://pallas-agent.com/download/mac">下载 Mac 版</a> · <a href="https://pallas-agent.com/downloads/Pallas-Phone-Control-Installer.zip">手机操控安装器（Mac）</a> · <a href="#开通手机操控">开通手机操控</a> · <a href="README.md">English</a>
</p>

**Pallas Agent**（[pallas-agent.com](https://pallas-agent.com/zh/)）是为 **iPhone、iPad 和 Mac** 打造的原生 Swift / SwiftUI 私人 AI 助理。每台设备上都有自己的 Pallas：你在同一个「主对话」里一天天接着聊，在「任务」里统一看进展和确认，再通过端到端加密的「房间」把几台设备串起来协作。Pallas 可以[操作你已登录的 iPhone App](https://pallas-agent.com/zh/features/iphone-app-control)（不用交密码）、[替你拨打可随时真人接管的 AI 电话](https://pallas-agent.com/zh/features/ai-phone-calls)、[在内置浏览器里填表](https://pallas-agent.com/zh/features/ai-web-browser)、[在手机上直接跑 Python 和本地 Linux](https://pallas-agent.com/zh/features/local-linux-and-mini-apps)，或[在房间里让 Mac 的多助手与手机分工接力](https://pallas-agent.com/zh/features/multi-device-ai)。

不登录 Pallas 账号也能直接用。执行过程、已登录 App 状态、可编辑记忆和授权文件都留在你自己的设备上；模型推理从设备直连你选择的 AI 服务——支持 **ChatGPT**、**DeepSeek**、**Claude**、**Gemini**、**Apple 云端模型**（iOS 27+）、下载到手机的**本机离线模型**，或任意 OpenAI 兼容 API——内置移动端适配的 [DeepSeek Harness](https://github.com/deepseek-ai/deepseek-harness) 引擎。

- **文档与对比：**[对比云端 Agent](https://pallas-agent.com/zh/compare/pallas-vs-cloud-agents) · [对比 Grok Bot 与 Meta Muse](https://pallas-agent.com/zh/compare/pallas-vs-grokbot-and-muse) · [对比苹果快捷指令与 Siri](https://pallas-agent.com/zh/compare/pallas-vs-apple-shortcuts) · [对比云端 AI 打电话应用](https://pallas-agent.com/zh/compare/pallas-vs-ai-calling-apps) · [安全与隐私架构](https://pallas-agent.com/zh/features/safety-and-privacy) · [开源核心](https://pallas-agent.com/zh/features/open-core) · [真实场景实测](https://pallas-agent.com/zh/use-cases/)

**iOS 0.5.4** · **Mac 0.1.13** · 2026-12-29 · iOS 18+ / macOS 13+（Apple 芯片）

<p align="center">
  <img src="assets/pallas-front.webp" width="900" alt="正面端坐在雪山前的兔狲">
</p>

## 实录演示

<table>
  <tr>
    <td align="center" valign="top" width="50%">
      <a href="assets/pallas-rooms-demo-zh.mp4"><img src="assets/pallas-rooms-demo-zh-cover.jpg" width="280" alt="Pallas 房间：一条指令，两台设备，4 分 48 秒"></a><br>
      <a href="assets/pallas-rooms-demo-zh.mp4"><b>▶ Pallas 房间：Mac + iPhone 双机实录（58 秒，有声）</b></a><br>
      <sub>Mac Studio 上 3 个独立 AI + iPhone 17 Pro · 真实耗时 4 分 48 秒</sub>
    </td>
    <td align="center" valign="top" width="50%">
      <a href="assets/pallas-phone-demo-30s.mp4"><img src="assets/pallas-phone-demo-30s-cover.jpg" width="280" alt="Pallas 手机操控：一条消息交代四件事，iPhone 真机实录"></a><br>
      <a href="assets/pallas-phone-demo-30s.mp4"><b>▶ 手机操控：一条消息办四件事（30 秒，有声）</b></a><br>
      <sub>iPhone 真机实录，部分加速</sub>
    </td>
  </tr>
</table>

**Pallas 房间（58 秒）：** 一条指令，两台设备接力完成，真实耗时 4 分 48 秒。
1. **第 3 秒** — Mac Studio 上三个独立 AI（**Iris**、**Owen**、**Mia**）和 **iPhone 17 Pro** 同时出现在同一个房间里。
2. **第 12–36 秒** — Iris 给出礼赠切入角度；iPhone 自动操控 TikTok 与 Instagram Reels 检索真实买家评论，在本机生成 Excel 并发回房间，Mac 上的 Owen 接手核对并按购买意向排序。
3. **第 47 秒** — Mia 依据最强问价信号起草好英文回复。

**手机操控（30 秒）：** 一条消息连续办完四件事——微信发消息、刷 10 条 TikTok 挑出最喜欢的一条、整理 X 信息流最热 3 条帖子，以及用最新两张照片在 Vinted 上架卫衣（自动识别 Vinted 至少要 3 张图，存为草稿并建议补拍水洗标）。

## 开始使用

通过 [TestFlight](https://testflight.apple.com/join/73Pbt1su) 安装 iPhone / iPad 版，或[下载 Mac 版](https://pallas-agent.com/download/mac)（Apple 芯片，macOS 13+）。

不登录 Pallas 账号就能用：登录 ChatGPT 或 DeepSeek，填写自己的 API Key（OpenAI、Anthropic、Gemini、OpenRouter 或任意 OpenAI 兼容接口），在 iOS 27+ 上直接使用 Apple 云端模型，或在「设置 › 模型 › 本机模型」下载离线模型。也可以通过 Apple 登录 Pallas 账号并填邀请码，直接使用公司配置的模型与电话号码。

[AI 打电话](#ai-打电话)支持使用自己的 Twilio 号码与 OpenAI Key，或公司管理员分配的号码。[手机操控](#开通手机操控)在 iOS 27+ 上可直接在手机里开通，iOS 18–26 可用 Mac 版或 Mac 安装器装。

## 主要功能

### 操作已登录的 iPhone App

> 「在备忘录新建一条『周五清单』，写上『下午三点取快递』。」

<img src="assets/phone-control.webp" width="360" alt="兔狲伸爪点按手机上的备忘录">

Pallas 结合无障碍控件树、端侧 OCR 与点前屏幕核对，直接在你已登录的第三方 App 里看屏幕、点按、滑动和输入。它能跨页连续往下读评论和长列表、点开折叠正文，并在回复里只给真正在屏幕上读到过的内容加引号。

默认在打开 App、发送、删除或付款前停下来等你确认；切回 Pallas 或锁屏即可立刻停下。打开「允许电脑看实时画面」后，配对的 Mac 可以实时观看手机操作过程，锁屏和灵动岛会亮起绿色眼睛标识。装好后可拔线使用，已在 iPhone 17 Pro 的 iOS 27 上用蜂窝网络验证。

#### 开通手机操控

手机操控是 TestFlight 版里的可选功能，需要另外安装配套的操控组件：

- **在手机上开通**（iOS / iPadOS 27 或更新版本）：**点对话顶上的 Pallas › 手机操控**，点「开通」，跟着输入框上方的引导卡片完成本地网络、VPN、配对、登录安装用的免费 Apple 账号（与 Pallas 账号无关）和信任开发者。之后续期自动完成。插件源码在 [pallas-phone-control](https://github.com/deemo0666/pallas-phone-control)。
- **用 Mac 开通**（iOS / iPadOS 18–26，或经 USB 安装）：在 **Pallas Mac 的「手机操控」页**直接安装并自动续签，或[下载独立 Mac 安装器](https://pallas-agent.com/downloads/Pallas-Phone-Control-Installer.zip)（Developer ID 签名并公证，macOS 13+，免费账号签名每 7 天续签一次）。

装好后在「手机操控」里点「试一下」，确认计算器测试通过。如果电脑上已经在用 `dsh web`，也可以通过 Pallas iPhone 操控插件经 USB 安装，见[插件的 USB 安装说明](https://github.com/deemo0666/pallas-iphone-dsh-plugin/blob/main/README.zh-CN.md#给-iphone-安装-runner)。

### 房间：iPhone、iPad 和 Mac 分工接力

> 「让书房的 iPad 清理这份报名表，再用我的 Mac 把这段视频转成 MP4，结果都传回来。」

<img src="assets/device-link.webp" width="360" alt="像素兔狲把 iPhone、iPad 和 Mac 连在一起">

- **云端加密房间**（不靠电脑就能建）：最多 12 台设备加入同一个端到端加密房间，单文件最大 2 GB、单消息最多 128 个附件，支持离线补收与推送通知。
- **Mac 宿主房间**：挂接 Mac 本地目录，并把 Mac 上多个独立分工的 AI 助手与 iPhone / iPad 放在一起协同。
- **房内深度协同**：支持房内交互卡片、小应用、定时派活、跨设备代确认（别的设备要授权的事直接在房间里点）、交办完成后自动交回发起方，以及 Mac 拟好批量代发消息单子、一次授权由手机照单发出。
- **发链接请别人加入**：各带各的 Pallas 进同一个房间；别人 @ 你的 Pallas 时它只回复聊天，不动你的文件、设备和个人记忆。
- **我的设备**：**点对话顶上的 Pallas › 我的设备**扫码配对；在手机上查看 Mac 的主对话与本机界面完全统一，支持局域网发现与 Tailscale 跨网直连。

### Pallas Mac 版：工作台、多助手小队与后台桌面操控

[Pallas Mac 版](https://pallas-agent.com/zh/features/mac-workbench-and-teams)（Apple 芯片，macOS 13+）把同一套体验延伸到桌面重活：

- **工作台**：对话旁的自由视觉画布，支持可双击编辑的 Mermaid 思维导图、全屏演示稿、按钮触发办事与 7 / 30 / 90 天历史趋势图。
- **多独立助手与「试做」模式**：一台 Mac 上同时运行多个各自独立记忆、工作区与隔离浏览器的 Pallas；开启「试做」后自动拦下外发邮件和短信，按样例验过再正式上线。
- **Pallas Computer Use**：独立原生子程序持有辅助功能与录屏权限（`设置 › 能力与权限 › 操作应用`），可操作最小化、被遮挡甚至跨桌面的窗口，不抢你当前屏幕。
- **桌面专属能力**：本地离线 `whisper.cpp` 语音听写、系统声音采集、右侧面板实时看手机画面，以及内置 iOS 18–26 手机操控安装与自动续签。

### AI 打电话

> 「帮我打给这家餐厅，订周五晚上两个人的位子。」

<img src="assets/ai-phone-calls.webp" width="360" alt="像素兔狲把手机举到耳边打电话">

Pallas 支持用你自己的 Twilio 云号码与 OpenAI API Key，或公司管理员分配的公司外呼号码（员工免填 Key），替你拨出真实电话。拨号前会先给你确认对方、号码和要办的事。

通话中提供实时双语字幕，你可以静音旁听、在聊天里悄悄补一句、让它现场翻相册或邮件找凭证，或随时一键接管、用 iPhone 麦克风自己说，说完再交还给 AI。挂断后 Pallas 会重新转写录音，方便对照完整字幕回放。

在**点对话顶上的 Pallas › 打电话**配置。

### 主对话、任务、交互卡片与项目

- **主对话**：一天天接着聊；聊长了自动分段，把摘要、计划模式和没做完的目标一起带过去。费时的活自动派到后台，主对话随时能接话。消息右滑回复、左滑看时间；侧栏垫在对话下面，集中列出房间与独立对话（长按 **+** 可开不进记忆的**无痕对话**）。
- **交互卡片与项目**：聊天里直接生成流式排版的交互卡片——滑杆、选单、表格、图表、地图与路线、计时器、实时汇率与价格，边写边出、手指改完直接交。要做几天的事存进「项目」，换个对话也能接着办。
- **任务**：唯一看进展和派活的地方——等你回答的排最前且能直接点答案，步骤按阶段和耗时展示，底部可直接交活（现在开始或以后再做），「自动化」支持随时暂停，结果完整保留且可搜索。
- **身份与记忆**：在性格页用自己的话直接写 Pallas 的「性格」（下一条消息就生效），随时查看或修改「关于你」和「学会的」，不想记住某段就点「别记这段」。

### 内置浏览器与「交给云端」

> 「在这家店的网站上找到退货表，按我上一笔订单填好。」

Pallas 在你本机网络的内置浏览器里开网页、点按、填表和上传文件，聊天里实时可见。随时点「接管」自己做一步，再点「交还给 Pallas」；遇到登录页直接用系统自动填充登录（Mac 端还支持多助手独立浏览器与按站点导入 Chrome 登录态）。

如果是只看公开网页的单次或定时监控、希望手机关机断网也按时跑完，可通过原生确认卡点**交给云端**（Cloud Tasks），并带明确预算上限。

### 内置 Python、手机上的本地 Linux 与离线小应用

<img src="assets/local-terminal.webp" width="360" alt="兔狲敲着键盘，在手机终端运行命令">

- **内置 Python 与文档处理**：模型写的 Python 直接在 App 内运行（提速 5–7 倍），读写 Word（`.docx`）、PowerPoint（`.pptx`）和 Excel（`.xlsx`）不用启动 Linux；原生支持读 PDF 与看你发来的视频、听音频片段。
- **本地 ARM64 Linux 虚拟机**：需要 bash 时在进程内启动完整 ARM64 Linux（QEMU 解释执行，无需越狱和 JIT），命令服务改用 Rust 降低内存占用并支持快照恢复。内置 bash、Python 3.12、Node 24、npm、curl、git、ripgrep，预装 pandas、NumPy、Matplotlib、DuckDB、PyArrow 和 Polars。
- **图表与离线小应用**：回复里直接渲染 Mermaid、数学公式、图表和可双向传数据的互动小应用；**资料库 › 成果**把所有对话的文件和小应用收在一起，离线也能直接打开。
- **本机离线模型**：在**设置 › 模型 › 本机模型**下载量化模型，不联网也能直接对话，提示词不出设备。

### 日历、提醒事项、快捷指令与自动化

授权后，Pallas 可查建日历与提醒事项、查通讯录、起草短信和邮件、把图片视频存进照片，并运行你已有的快捷指令。

在对话或任务页直接把重复工作设成「自动化」。配上快捷指令自动化后锁屏也能准点开始；不配时到点发通知或在系统允许时后台运行。支持随时暂停/恢复、看历史运行记录，以及编辑「做法备注」供下次参考。

### 连接远程 DSH 主机与 SSH

在「我的设备」切换到运行 `dsh web` 的电脑，或直接添加 SSH 主机，在手机上调用远程主机的 shell、文件、插件、技能或内置终端。电脑端装有 [open-computer-use](https://github.com/iFurySt/open-computer-use) 等桌面操控工具时，也可从远程对话操作电脑应用。

## 其他功能

- **统一权限**：iOS 与 Mac 共用「设置 › 权限」里的权限档位，选一次对所有对话生效；新增两项「自动允许」开关（房间里有其他人时自动失效），允许过的操作可在「确认记录」里随时撤销。
- **对话里管 MCP 和技能**：支持网页 OAuth 登录 MCP 服务器，说一句就能添加或移除；技能可从 GitHub 链接、粘贴文本、文件或文件夹导入，也可在**Pallas 主页 › 扩展 › 插件市场**直接安装插件。
- **教育专版**（**设置 › 通用 › 教育专版**）：不替学生写答案，按当前需要出带分级提示的动手卡片并记录掌握情况，隔天复测通过才记为学会。
- **Siri、快捷指令、小组件与灵动岛**：Siri、快捷指令、操作按钮和新建自动化默认进入主对话；iOS 26 起支持按住说话与后台持续回复。
- **历史搜索、存储管理与分享回放**：资料库可搜到主对话的每一天，在「存储空间」按项清理缓存；支持导出文字、图片、Markdown、离线 HTML 或加密分享链接，回放可带进新对话接着聊。
- **小教程与无障碍**：不知道功能在哪直接问 Pallas，或在**设置 › 关于**打开小教程；全文跟随系统字号缩放，支持 11 种界面语言。
- **操作复盘**：录屏时采集屏幕文字，结束后在新对话里回顾你做了什么、卡在哪一步。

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
