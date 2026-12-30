<h1 align="center">Pallas Agent</h1>

<p align="center">
  <b>A personal AI agent for iPhone, iPad, and Mac — handles chores in your signed-in apps, on the web, and over the phone.</b><br>
  <a href="https://pallas-agent.com/">Website</a> · <a href="https://testflight.apple.com/join/73Pbt1su">Join the TestFlight beta</a> · <a href="https://pallas-agent.com/download/mac">Download for Mac</a> · <a href="https://pallas-agent.com/downloads/Pallas-Phone-Control-Installer.zip">Phone Control Installer (Mac)</a> · <a href="#turn-on-phone-control">Set up phone control</a> · <a href="README.zh-CN.md">简体中文</a>
</p>

**Pallas Agent** ([pallas-agent.com](https://pallas-agent.com/)) is a native Swift and SwiftUI personal AI agent for **iPhone, iPad, and Mac**. Each of your devices has its own Pallas: talk to it in one ongoing **Main Chat** that carries on from day to day, and track everything it handles under **Tasks**. Ask Pallas to [operate your signed-in iPhone apps](https://pallas-agent.com/features/iphone-app-control) without giving up passwords, [place real AI phone calls with instant human takeover](https://pallas-agent.com/features/ai-phone-calls), [fill forms in its built-in web browser](https://pallas-agent.com/features/ai-web-browser), add events to Calendar, or [coordinate tasks and files across iPhone, iPad, and Mac](https://pallas-agent.com/features/multi-device-ai) in end-to-end encrypted device group chats.

Execution, signed-in app sessions, long-term memory, and authorized files stay on your own devices. Model inference goes directly from your device to the provider you choose (ChatGPT sign-in, DeepSeek sign-in, or any OpenAI-compatible API). The mobile-adapted [DeepSeek Harness](https://github.com/deepseek-ai/deepseek-harness) engine runs locally on device.

- **Guides & comparisons:** [How Pallas compares to cloud agents](https://pallas-agent.com/compare/pallas-vs-cloud-agents) · [vs. Apple Shortcuts & Siri](https://pallas-agent.com/compare/pallas-vs-apple-shortcuts) · [vs. Open Minis](https://pallas-agent.com/compare/pallas-vs-open-minis) · [Safety & privacy architecture](https://pallas-agent.com/features/safety-and-privacy) · [Verified use cases](https://pallas-agent.com/use-cases/)

**0.5.4** · 2026-12-01 · iOS 18+

<p align="center">
  <img src="assets/pallas-front.webp" width="900" alt="The Pallas cat facing forward against snowy mountains">
</p>

## Getting started

Install the app from TestFlight, then sign in with ChatGPT or DeepSeek, or add an OpenAI-compatible endpoint. Your conversation with Pallas opens in the **Main Chat**, and you can switch models from the composer. [AI phone calls](#ai-phone-calls) use a separately configured cloud number and API key. [Phone control](#turn-on-phone-control) sets up on the device on iOS 27, or through the Mac installer on iOS 18–26.

## What you can do

### AI phone calls

> “Call this restaurant and book a table for two on Friday night.”

<img src="assets/ai-phone-calls.webp" width="360" alt="A pixel-art Pallas cat holding a phone to its ear">

Pallas places a real call from your Twilio number, and a voice AI speaks on your behalf. By default it shows you the recipient, number and purpose before dialing. Follow live captions, listen in, take over with your iPhone’s microphone, hand the call back or hang up. Pallas asks in the app when it needs a decision from you. After the call, Pallas transcribes the recording again for a cleaner transcript, and you can play back the recording with its captions and see the outcome.

<img src="assets/screenshot-call.jpg" width="300" alt="A call screen: Pallas books a table at Bella Vista Trattoria while you listen in">

Set up a Twilio number for outgoing calls and an OpenAI API key in **Settings → Capabilities → AI Phone Calls**, then tell Pallas what the call should accomplish in an on-device chat.

### Main Chat and Tasks

<p>
  <img src="assets/screenshot-main-chat.jpg" width="280" alt="The Main Chat: Pallas suggests three quiet vegetarian restaurants for an anniversary dinner">
  <img src="assets/screenshot-about-you.jpg" width="280" alt="The About You memory on Pallas's Page">
</p>

The **Main Chat** carries on from day to day. When it gets long, Pallas starts a new segment that carries a summary and the open work forward. Open a **Side Chat** for something separate, or an **Incognito Side Chat** that Pallas won't remember, and use **Bring to Main Chat** to bring the result back.

**Tasks** lists what Pallas is working on and what is waiting for you. You can approve a step right from its notification.

**Pallas's Page** shows what Pallas is doing now, what it did each day, the decisions you made, and its two memories: **About You** and **Notes**. Use **Don't Remember This** on a message you sent to keep it out of memory.

### Work across multiple iPhones, iPads and Macs

> “Have my iPad in the study clean up this signup sheet, then use my Mac to convert this video to MP4. Send both results back here.”

<img src="assets/device-link.webp" width="360" alt="A pixel-art Pallas cat connecting an iPhone, iPad and Mac">

- To pair **iPhones and iPads**, open **My Devices** in Pallas. Tap **Show This Device’s Code** on one device and **Scan to Connect** on the other. Paired devices can send files directly to one another. When you hand off a task, the receiving device runs it in a new chat. Keep Pallas open with the on-device engine enabled on that device.
- To add a **Mac**, run `dsh web` with the Pallas pairing plugin. Generate a QR code on the plugin page and scan it from **My Devices** on your iPhone or iPad. Hand the Mac a task and its attachments, and follow its progress on the device that sent it. [Pallas iPhone DSH Plugin](https://github.com/deemo0666/pallas-iphone-dsh-plugin)
- **Group chats** put your devices in one conversation once a Mac is paired. Tap **+** next to **Group Chats** in the drawer, add devices, and @-mention a device to give it a task. Each device works with its own Pallas, and its reply and files come back to the group.

**My Devices** discovers devices on the same local network. To connect across networks, join the paired devices to the same Tailscale network.

### Calendar, reminders and scheduled tasks

With permission, Pallas can look up calendar events and contacts, create events and reminders, prepare text or email drafts, and run your existing Shortcuts.

Schedule recurring work. With a Shortcuts automation, a task starts on time even when the phone is locked. Otherwise iOS can notify you when it’s due or run the task in the background when the system allows. Work that needs the screen waits for you to open Pallas. You can view past runs and edit the **How-To Notes** Pallas follows next time.

<img src="assets/screenshot-schedule.jpg" width="300" alt="A daily morning message with the weather and a reminder, run once to preview it">

### Browse the web for you

> “Find the return form on this store’s website and fill it in for my last order.”

Pallas opens pages in its built-in browser, clicks, fills in forms and submits them, and you can watch it work live in the chat. Tap **Take Over** to do a step yourself, then **Hand Back to Pallas**. When a page asks you to sign in, you sign in yourself, and AutoFill offers your saved passwords.

### Control other apps

> “Create a note in Notes called Friday list and write ‘pick up the parcel at 3 pm.’”

<img src="assets/phone-control.webp" width="360" alt="The Pallas cat tapping a note on a phone">

Pallas reads the screen, taps, swipes and types on the device, then checks the result. Models that accept images can see screenshots. Text models can read text and positions recognized on the device. The runner can check each step of a multi-step plan and have the model look again when the screen changes.

By default, Pallas asks before key actions such as opening an app, sending, deleting or paying. Switch back to Pallas or lock the phone to stop control. After setup, phone control works unplugged. Cellular-only operation was verified on an iPhone 17 Pro running iOS 27.

#### Turn on phone control

Phone control is an optional feature of the TestFlight version and needs a separate control component. Two ways to install it:

- **On the device** (iOS / iPadOS 27 or later): in Pallas Agent, open **Settings › Capabilities › Phone Control**, tap **Install Plugin**, then **Start Setup**. A card above the message box takes you through each step: allow local network access and the VPN, pair in Settings, sign in with a free Apple Account and trust the developer. If Developer Mode has never been on, a few steps come first, with one restart. Renewals then happen on their own. The plugin's source is [pallas-phone-control](https://github.com/deemo0666/pallas-phone-control).
- **With the Mac installer** (iOS / iPadOS 18–26, or if you'd rather use a computer; beta): on a Mac with macOS 13 or later, [download the Pallas Phone Control Installer](https://pallas-agent.com/downloads/Pallas-Phone-Control-Installer.zip), unzip and open it, connect the device that has Pallas Agent from TestFlight with a cable, click **Install Phone Control**, turn on Developer Mode and sign in to your Apple Account when the window asks, then trust the developer under **Settings › General › VPN & Device Management** on the device. Free-account signatures expire after 7 days; connect the Mac again before then and reinstall. The installer has not yet been through a full acceptance run with a real free account.

Then tap **Try Phone Control** under **Settings › Capabilities › Phone Control** and check that the Calculator test passes. If you already use DSH Web on a computer, the Pallas iPhone Control plugin can also install the component over USB; see the [plugin's USB instructions](https://github.com/deemo0666/pallas-iphone-dsh-plugin/blob/main/README.md#install-the-runner-on-the-iphone).

### Run code and work with files on the phone

<img src="assets/local-terminal.webp" width="360" alt="The Pallas cat typing at a phone terminal">

The first time the local engine calls bash, Pallas starts an arm64 Linux virtual machine and mounts the workspace. QEMU interprets the guest’s instructions, and later runs can resume from a snapshot. The VM includes bash, Python, Node.js, npm, curl, git and ripgrep, with pandas, NumPy, Matplotlib, DuckDB, PyArrow and Polars preinstalled, for running scripts, cleaning up Excel spreadsheets and generating documents.

The workspace, attachments and output live in the app. You can grant Pallas access to read, write and search other folders. Install DSH plugins from npm or import them from a computer. Skills can be imported from a GitHub link or a local package.

### Charts and mini apps in replies

<img src="assets/screenshot-chart.jpg" width="300" alt="A reply with a chart of a year of US gas prices and the CSV file it came from">

Replies can include charts and diagrams, Mermaid, and math. Pallas can also make a small interactive app right in the reply. The **Library** collects the **Outputs** of every chat, files and apps alike, and opens them for a quick look.

### Connect to a remote DSH host

Switch to a computer running `dsh web` from **My Devices** to run the conversation and its tools on that host. To connect by address, enter a DSH Web address reachable from your phone and the token from the launch link under **My Devices → Advanced → Connect with Host Address**. You can also open a remote terminal over SSH.

With a desktop control tool installed on the host, you can operate desktop apps from a remote chat. [open-computer-use](https://github.com/iFurySt/open-computer-use)

## One message, three jobs

<p align="center">
  <a href="assets/pallas-demo-en.mp4"><img src="assets/pallas-demo-en-preview.gif" width="270" alt="Pallas Agent creates a calendar event, cleans a signup list and builds a brief on a Mac"></a><br>
  <a href="assets/pallas-demo-en.mp4">▶ Watch the full video (42 seconds, with sound)</a>
</p>

1. Pallas reads the time and place from an event poster, creates it in Calendar and sets a one-hour alert.
2. It runs Python on the phone to clean 29 signup rows, remove duplicates, flag missing email and produce a CSV and signup report.
3. On the paired Mac, it finds the latest installer package, builds an event brief as a web page and sends it back.

The demo ran over 5G. The job took about six and a half minutes, and all three outputs came back to the phone.

## More features

- **History search** finds what you talked about before.
- **Chat** supports streaming, expandable reasoning and tool details, and sub-agent transcripts. **Select Text** and **Quote** let you pick out part of a message, and you can save images and videos to Photos. Attachments have no size limit. Pin, file or archive conversations, and use the split layout on iPad. API keys are stored in the system Keychain.
- **Permissions**: one level under **Settings › Permissions** decides when Pallas asks before acting, and **Full Auto** lets a conversation run without asking.
- **Plugins** install from one **Add Plugin** entry, or browse the **Plugin Market**.
- **Storage** shows what is taking space in the app and lets you clear it.
- **Siri, Shortcuts and widgets** can open chats or start tasks. Press-to-talk and continued replies in the background are available from iOS 26.
- **Sharing and replay** support export as text, an image, Markdown or offline HTML, encrypted share links, and continuing a replay in a new chat.
- **Activity Review** is in testing in development builds. It captures screen text while you record so Pallas can review what you did and where you got stuck in a new chat.

## Related repositories

- Corresponding source for the Linux VM in the TestFlight build, including the Linux kernel, QEMU patches and guest components. [Pallas VM](https://github.com/deemo0666/pallas-vm)
- The upstream project for Pallas's built-in engine, the `dsh` command and the DSH Web host. [DeepSeek Harness (DSH)](https://github.com/deepseek-ai/deepseek-harness)
- Computer pairing, iPhone control and USB setup in DSH Web. [Pallas iPhone DSH Plugin](https://github.com/deemo0666/pallas-iphone-dsh-plugin)
- The companion runner for screen reading, taps and typing on iPhone, with a macOS installer kit. [Pallas iPhone Runner](https://github.com/deemo0666/pallas-iphone-runner)

## Feedback

Questions and suggestions are welcome in [Issues](../../issues).

## Copyright and license

Copyright © 2026 deemo0666.

The source code in this repository is licensed under the [Apache License 2.0](LICENSE). You may use the project names, app icons and logo, Pallas cat artwork, and videos and images in `assets/` only to refer to or link to this project. Use your own name and icon for builds you distribute. See [NOTICE](NOTICE) for the full terms.

Third-party components keep their own licenses. See `App/ThirdPartyLicenses.txt` and **Settings › About** in the app.

Pallas Agent ([pallas-agent.com](https://pallas-agent.com/), `deemo0666/pallas-agent`) is an independent Apple-ecosystem personal agent project and is not affiliated with DeepSeek, VinkuraAI's Pallas-agent, or Pallas Chat.
