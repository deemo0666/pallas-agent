<h1 align="center">Pallas Agent</h1>

<p align="center">
  <b>打破两堵墙——App 的墙，和设备的墙——让 AI 真正带着你的上下文替你把事办成。</b><br>
  <a href="https://pallas-agent.com/zh/">官网</a> · <a href="https://testflight.apple.com/join/73Pbt1su">加入 TestFlight 测试</a> · <a href="https://pallas-agent.com/download/mac">下载 Mac 版</a> · <a href="https://pallas-agent.com/downloads/Pallas-Phone-Control-Installer.zip">手机操控安装器（Mac）</a> · <a href="#开通手机操控">开通手机操控</a> · <a href="README.md">English</a>
</p>

今天，你的上下文被困在两个地方：锁在云端 Agent 进不去的已登录 App 里（银行、聊天、药房、运营商），又散落在口袋里的手机、家里的 Mac 和抽屉里的旧 iPad 之间。于是你只能天天给自己的 App 和设备当快递员——截图、转发，换一个 AI 又得重新自我介绍一遍。

**Pallas Agent**（[pallas-agent.com](https://pallas-agent.com/zh/)）想做打破这两堵墙的那一层：它住在你自己的 iPhone、iPad 和 Mac 上，经你点头后直接在你已登录的 App 里读取和办事，让几台设备互相接力，把上下文牢牢留在你手里——**换模型、换设备，永远不用重新介绍自己。你的账号和上下文跟着你走，你的 Agent 跟着你的上下文走。**

- **延伸阅读：**[对比云端 Agent](https://pallas-agent.com/zh/compare/pallas-vs-cloud-agents) · [对比 Grok Bot 与 Meta Muse](https://pallas-agent.com/zh/compare/pallas-vs-grokbot-and-muse) · [对比快捷指令与 Siri](https://pallas-agent.com/zh/compare/pallas-vs-apple-shortcuts) · [对比 AI 打电话应用](https://pallas-agent.com/zh/compare/pallas-vs-ai-calling-apps) · [安全与隐私](https://pallas-agent.com/zh/features/safety-and-privacy) · [真实场景实测](https://pallas-agent.com/zh/use-cases/)

**iOS 0.5.4** · **Mac 0.1.13** · 2026-12-29 · iOS 18+ / macOS 13+（Apple 芯片）

<p align="center">
  <img src="assets/pallas-front.webp" width="900" alt="正面端坐在雪山前的兔狲">
</p>

## 看它怎么打破这两堵墙

<table>
  <tr>
    <td align="center" valign="top" width="50%">
      <a href="assets/pallas-phone-demo-30s.mp4"><img src="assets/pallas-phone-demo-30s-cover.jpg" width="280" alt="打破 App 的墙：一条消息在 iPhone 上连续办完四件事"></a><br>
      <a href="assets/pallas-phone-demo-30s.mp4"><b>▶ 打破 App 的墙（30 秒，真机实录）</b></a><br>
      <sub>一条消息连办四件事 · 部分加速</sub>
    </td>
    <td align="center" valign="top" width="50%">
      <a href="assets/pallas-rooms-demo-zh.mp4"><img src="assets/pallas-rooms-demo-zh-cover.jpg" width="280" alt="打破设备的墙：Mac Studio 上 3 个 AI 和 iPhone 17 Pro 在同一个房间接力"></a><br>
      <a href="assets/pallas-rooms-demo-zh.mp4"><b>▶ 打破设备的墙（58 秒，Mac + iPhone）</b></a><br>
      <sub>Mac Studio 上 3 个独立 AI + iPhone 17 Pro · 真实耗时 4 分 48 秒</sub>
    </td>
  </tr>
</table>

- **打破 App 的墙（30 秒真机实录）**：一条消息，iPhone 自己连办四件事——微信发消息、刷 10 条 TikTok 挑一条、整理 X 最热 3 条帖子、拿相册照片在 Vinted 挂卫衣（发现少图后存草稿并提醒补拍）。全程不用把密码交给云端。
- **打破设备的墙（58 秒双机实录）**：Mac Studio 上 3 个分工不同的 AI（**Iris**、**Owen**、**Mia**）和一部 **iPhone 17 Pro** 在同一个房间里——Iris 定切入角度，手机自动去 TikTok 和 Instagram Reels 找买家评论并做成 Excel 发回房间，Owen 接手排序，最后 Mia 写好回复草稿。真实耗时 4 分 48 秒。

---

## 一、打破 App 的墙

真正麻烦的日常琐事，大多不在 API 里，而在你已经登录的 App、网页和电话里。

### 直接操作你已登录的手机 App

<img src="assets/phone-control.webp" width="360" alt="兔狲伸爪点按手机上的备忘录">

> 「在备忘录新建一条『周五清单』，写上『下午三点取快递』。」

Pallas 直接在你的 iPhone 上打开 App、看屏幕、翻页、点按和输入，账号密码和 Face ID 始终留在你手机里。打开 App、发消息、删除或付款前，默认先停下来等你点头；切回 Pallas 或锁屏就能立刻叫停。配对的 Mac 也能在旁边实时看着屏幕。

#### 开通手机操控

手机操控是 TestFlight 版的可选功能，需要安装配套的操控组件：

- **iOS / iPadOS 27 及以上**：点对话顶上的 **Pallas › 手机操控**，点「开通」，跟着卡片一步步完成，之后自动续期。源码见 [pallas-phone-control](https://github.com/deemo0666/pallas-phone-control)。
- **iOS / iPadOS 18–26（或用电脑装）**：在 **Pallas Mac 的「手机操控」页**插线安装并自动续期，或直接[下载 Mac 安装器](https://pallas-agent.com/downloads/Pallas-Phone-Control-Installer.zip)安装（免费 Apple 账号每 7 天续一次）。

装好后点「试一下」，确认计算器测试通过即可。如果电脑上已经在用 `dsh web`，也可以通过 [DSH 插件经 USB 安装](https://github.com/deemo0666/pallas-iphone-dsh-plugin/blob/main/README.zh-CN.md#给-iphone-安装-runner)。

### 替你打真实电话

<img src="assets/ai-phone-calls.webp" width="360" alt="像素兔狲把手机举到耳边打电话">

> 「帮我打给这家餐厅，订周五晚上两个人的位子。」

有些事连 App 都没有，只能打电话。Pallas 用你的 Twilio 号码（或公司管理员配好的号码）替你拨出真实电话：拨号前先确认对方、号码和目的；通话中有实时双语字幕，可以旁听、在聊天里悄悄补一句、让它现场翻相册找凭证，随时一键切回自己说。挂断后可对照字幕回放录音。在对话顶上点 **Pallas › 打电话** 配置。

### 替你上网填表，也能联动系统与桌面应用

- **内置浏览器与交给云端**：在你自己的网络里打开网页、点按、填表和上传文件，聊天里实时可见，随时点「接管」或用系统自动填充登录。只看公开网页的定时监控，也可确认后「交给云端」，手机关机断网照样按时交报告。
- **系统与桌面**：直接查建日历和提醒事项、查通讯录、起草短信邮件、跑快捷指令和 Siri；在 Mac 上还能在后台操作电脑软件，不抢你正在看的屏幕。

---

## 二、打破设备的墙

每台设备都能单独干活；放进同一个房间，它们就能接力。

### 加密房间：iPhone、iPad 和 Mac 分工接力

<img src="assets/device-link.webp" width="360" alt="像素兔狲把 iPhone、iPad 和 Mac 连在一起">

> 「让书房的 iPad 整理这份报名表，再用 Mac 把视频转成 MP4，结果都发回来。」

不用电脑就能把你的 iPhone、iPad 和 Mac 拉进同一个加密房间。出门拿手机交代一句，重活派给家里的 Mac，纯手机 App 交给手边的 iPhone，做完结果自动交回来；别的设备要确认的步骤，在你手头这台设备里就能直接点允许。

也可以发链接请别人进房，各带各的 Pallas。别人 @ 你的 Pallas 时它只回复聊天，碰不到你的文件、设备和个人记忆。

### Pallas Mac 版与远程电脑

在 Apple 芯片的 Mac 上，Pallas 还带有对话旁的自由画布（思维导图、演示稿、走势图），以及各自独立记忆和浏览器的多助手小队——担心出错可以先开「试做」，发邮件和短信前会拦下来让你按样例验收。也可以在「我的设备」里连接远程 `dsh web` 或 SSH 主机。

---

## 三、把上下文留在你自己手里

换模型、换设备，永远不用重新介绍自己。

### 一个一直用下去的主对话，一份由你掌控的记忆

- **主对话与任务**：所有事在同一个「主对话」里一天天接着聊，聊长了自动带着摘要继续；右滑回复，左滑看时间。正在办的事、等你确认的和定时自动化都收在右上角「任务」里。
- **性格与记忆都在明面上**：Pallas 的「性格」直接用你自己的话写，下一条消息就生效；「关于你」和「学会的」随时可改可删，不想记的就点「别记这段」或开无痕对话。
- **交互卡片与项目**：能点、能拖、能排的直接出卡片让你动手改，不用打一大段字；跨几天的事存进「项目」，换个对话照样接得上。

### 手机单机就能干重活，文件不离机

<img src="assets/local-terminal.webp" width="360" alt="兔狲敲着键盘，在手机终端运行命令">

整理表格、读写 Word / PowerPoint / Excel、读 PDF、看视频、跑 Python 和 Linux 命令，手机自己就能做完；需要反复用的小工具，一句话就能做成离线小应用收在「资料库 › 成果」里。你的文件留在自己设备上，不用传去第三方云端沙盒。

### 自由换模型，不绑死任何一家

不登录账号也能直接用。连 **ChatGPT**、**DeepSeek**、**Claude**、**Gemini**、**Apple 云端模型**（iOS 27+），或填自己的 API Key，也可以把离线模型直接下到手机上无网对话。聊天里说一句就能装技能、插件和 MCP；还有面向学生的「教育专版」，分步提示而不直接给答案。

---

## 开始使用

安装 [TestFlight 版](https://testflight.apple.com/join/73Pbt1su)（iPhone / iPad）或 [Mac 版](https://pallas-agent.com/download/mac)，选一个模型就能直接开始。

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
