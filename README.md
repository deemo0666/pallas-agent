<h1 align="center">Pallas Agent</h1>

<p align="center">
  <b>A personal AI agent for iPhone, iPad, and Mac — handles chores in your signed-in apps, on the web, over the phone, and across your devices.</b><br>
  <a href="https://pallas-agent.com/">Website</a> · <a href="https://testflight.apple.com/join/73Pbt1su">Join the TestFlight beta</a> · <a href="https://pallas-agent.com/download/mac">Download for Mac</a> · <a href="https://pallas-agent.com/downloads/Pallas-Phone-Control-Installer.zip">Phone Control Installer (Mac)</a> · <a href="#turn-on-phone-control">Set up phone control</a> · <a href="README.zh-CN.md">简体中文</a>
</p>

**Pallas Agent** ([pallas-agent.com](https://pallas-agent.com/)) is a native Swift and SwiftUI personal AI agent for **iPhone, iPad, and Mac**. Each device runs its own Pallas: talk to it in one ongoing **Main Chat**, track work and approvals under **Tasks**, and link your devices in end-to-end encrypted **Rooms**. Ask Pallas to [operate your signed-in iPhone apps](https://pallas-agent.com/features/iphone-app-control) without giving up passwords, [place real AI phone calls with instant human takeover](https://pallas-agent.com/features/ai-phone-calls), [fill forms in its built-in web browser](https://pallas-agent.com/features/ai-web-browser), [run Python and Linux directly on your phone](https://pallas-agent.com/features/local-linux-and-mini-apps), or [coordinate specialist assistants across iPhone, iPad, and Mac](https://pallas-agent.com/features/multi-device-ai).

Pallas works without an account. Execution, signed-in app sessions, editable memory, and authorized files stay on your devices. Model inference goes directly from your device to the provider you choose — **ChatGPT**, **DeepSeek**, **Claude**, **Gemini**, **Apple Private Cloud Compute** (iOS 27+), downloaded **on-device offline models**, or any OpenAI-compatible API — powered locally by the mobile-adapted [DeepSeek Harness](https://github.com/deepseek-ai/deepseek-harness) engine.

- **Guides & comparisons:** [vs. Cloud AI Agents](https://pallas-agent.com/compare/pallas-vs-cloud-agents) · [vs. Grok Bot & Meta Muse](https://pallas-agent.com/compare/pallas-vs-grokbot-and-muse) · [vs. Apple Shortcuts & Siri](https://pallas-agent.com/compare/pallas-vs-apple-shortcuts) · [vs. Standalone AI Calling Apps](https://pallas-agent.com/compare/pallas-vs-ai-calling-apps) · [Safety & privacy](https://pallas-agent.com/features/safety-and-privacy) · [Open Core](https://pallas-agent.com/features/open-core) · [Verified use cases](https://pallas-agent.com/use-cases/)

**iOS 0.5.4** · **Mac 0.1.13** · 2026-12-29 · iOS 18+ / macOS 13+ (Apple silicon)

<p align="center">
  <img src="assets/pallas-front.webp" width="900" alt="The Pallas cat facing forward against snowy mountains">
</p>

## See it in action

<table>
  <tr>
    <td align="center" valign="top" width="50%">
      <a href="assets/pallas-rooms-demo-en.mp4"><img src="assets/pallas-rooms-demo-en-cover.jpg" width="280" alt="Pallas Rooms: one message, Mac Studio with 3 AIs and iPhone 17 Pro, 4m 48s"></a><br>
      <a href="assets/pallas-rooms-demo-en.mp4"><b>▶ Pallas Rooms: Mac + iPhone (58s, with sound)</b></a><br>
      <sub>3 independent AIs on Mac Studio + iPhone 17 Pro · 4m 48s real time</sub>
    </td>
    <td align="center" valign="top" width="50%">
      <a href="assets/pallas-phone-demo-30s.mp4"><img src="assets/pallas-phone-demo-30s-cover.jpg" width="280" alt="Pallas Phone Control: one message, four tasks on a real iPhone"></a><br>
      <a href="assets/pallas-phone-demo-30s.mp4"><b>▶ Phone Control: 1 message, 4 apps (30s, with sound)</b></a><br>
      <sub>Real iPhone recording, sped up · Chinese captions</sub>
    </td>
  </tr>
</table>

**Pallas Rooms (58s):** One prompt across two devices in 4m 48s.
1. **0:03** — Three independent specialist AIs on Mac Studio (**Iris**, **Owen**, **Mia**) and an **iPhone 17 Pro** appear together in the same Room.
2. **0:12–0:36** — Iris proposes the gift angle; the iPhone takes over via phone control, searches TikTok and Instagram Reels for buyer comments, builds an Excel workbook on the phone, and sends it back to the Room where Owen ranks buyer intent.
3. **0:47** — Mia drafts a tailored reply based on the strongest signal.

**Phone Control (30s):** One prompt on a real iPhone completes four tasks back-to-back — sends a WeChat message, scrolls 10 TikTok videos and picks a favorite, scans the X feed for the top 3 trending posts, and drafts a Vinted listing from the 2 latest photos (catching Vinted's 3-photo minimum, saving the draft, and suggesting a care-tag photo).

## Getting started

Install the iOS / iPadOS app from [TestFlight](https://testflight.apple.com/join/73Pbt1su), or [download Pallas for Mac](https://pallas-agent.com/download/mac) (Apple silicon, macOS 13+).

You can start without signing in: use ChatGPT or DeepSeek, add your own API key (OpenAI, Anthropic, Gemini, OpenRouter, or any OpenAI-compatible endpoint), use Apple Private Cloud Compute on iOS 27+, or download an offline model under **Settings › Models › On-Device Models**. An optional **Pallas Account** (Sign in with Apple + invite code) connects company-managed models and phone numbers.

[AI phone calls](#ai-phone-calls) use either your own Twilio number and OpenAI API key or a company-assigned number. [Phone control](#turn-on-phone-control) sets up directly on the device on iOS 27+, or through Pallas for Mac / the Mac installer on iOS 18–26.

## What you can do

### Control signed-in iPhone apps

> “Create a note in Notes called Friday list and write ‘pick up the parcel at 3 pm.’”

<img src="assets/phone-control.webp" width="360" alt="The Pallas cat tapping a note on a phone">

Pallas operates third-party apps already signed in on your iPhone using the accessibility tree, on-device OCR, and a pre-tap screen check. It can scroll continuously across long lists and comments in any app, expand collapsed text, and quote only words actually read on screen.

By default, Pallas asks before key steps such as opening an app, sending, deleting, or paying. Switch back to Pallas or lock the phone to stop immediately. With **Live Phone Screen View** turned on, your paired Mac can watch the screen live while a green eye indicator appears on your Lock Screen and Dynamic Island. After setup, phone control works unplugged; cellular-only operation was verified on an iPhone 17 Pro running iOS 27.

#### Turn on phone control

Phone control is an optional feature of the TestFlight build and requires a companion control component:

- **On the device** (iOS / iPadOS 27 or later): **tap Pallas at the top of the chat › Phone Control**, tap **Set Up**, and follow the guided card above the message box (allow local network and VPN, pair in Settings, sign in with a free installation Apple Account — separate from any Pallas Account — and trust the developer). Renewals then happen automatically. Source: [pallas-phone-control](https://github.com/deemo0666/pallas-phone-control).
- **From a Mac** (iOS / iPadOS 18–26, or via USB): open **Pallas for Mac › Phone Control** (includes built-in USB installation and auto-renewal), or [download the standalone Mac installer](https://pallas-agent.com/downloads/Pallas-Phone-Control-Installer.zip) (Developer ID signed and notarized, macOS 13+; free-account signatures renew every 7 days).

Then tap **Try It** under **Phone Control** and confirm the Calculator test passes. If you already run `dsh web` on a computer, the Pallas iPhone Control plugin can also install the component over USB; see the [plugin's USB instructions](https://github.com/deemo0666/pallas-iphone-dsh-plugin/blob/main/README.md#install-the-runner-on-the-iphone).

### Rooms: iPhone, iPad, and Mac working together

> “Have my iPad in the study clean up this signup sheet, then use my Mac to convert this video to MP4. Send both results back here.”

<img src="assets/device-link.webp" width="360" alt="A pixel-art Pallas cat connecting an iPhone, iPad and Mac">

- **Cloud Encrypted Rooms** (no computer required): put up to 12 devices in one end-to-end encrypted Room with up to 2 GB per file and 128 attachments per message, plus offline catch-up and push notifications.
- **Mac Host Rooms**: mount local Mac folders and run multiple independent specialist AIs on Mac alongside your iPhone and iPad.
- **Cross-device collaboration**: Rooms support interactive cards, mini apps, scheduled dispatch, in-room approvals (approve another device's request right inside the Room), automatic hand-back when a delegated task finishes, and Mac-prepared batch message sheets approved once and sent by iPhone.
- **Invite other people**: share a Room link so each participant joins with their own Pallas. When someone else @-mentions your Pallas, it only chats and never touches your files, devices, or personal memory.
- **My Devices**: open **tap Pallas at the top of the chat › My Devices** to pair over QR code, view your Mac's Main Chat on iPhone with the same interface, discover LAN devices, or connect across networks via Tailscale.

### Pallas for Mac: Workbench, specialist squads & desktop control

[Pallas for Mac](https://pallas-agent.com/features/mac-workbench-and-teams) (Apple silicon, macOS 13+) extends the same Pallas experience to desktop workflows:

- **Workbench**: a freeform visual canvas beside chat with editable Mermaid mindmaps, full-screen Decks, action buttons, and 7/30/90-day trend charts.
- **Specialist Pallas squads & Trial Mode**: run multiple independent Pallas assistants on one Mac with separate memory, workspaces, and isolated browsers. **Trial Mode** holds outbound email and SMS until verified against your examples.
- **Pallas Computer Use**: an isolated native helper process (`Settings › Capabilities & Permissions › Operate Apps`) operates minimized, occluded, or other-Space windows without stealing your foreground screen.
- **Desktop extras**: offline `whisper.cpp` dictation, System Audio capture, Live Phone Screen View in the side panel, and built-in iOS 18–26 phone control setup and auto-renewal.

### AI phone calls

> “Call this restaurant and book a table for two on Friday night.”

<img src="assets/ai-phone-calls.webp" width="360" alt="A pixel-art Pallas cat holding a phone to its ear">

Pallas places real outbound phone calls using either your own Twilio number and OpenAI API key, or a company Twilio number assigned by your administrator (no personal keys required). Before dialing, it shows the recipient, number, and goal for confirmation.

During a call, follow live bilingual captions, listen in, whisper new instructions from chat, let Pallas pull receipts from Photos or email mid-call, or tap to take over with your iPhone's microphone and hand back anytime. Afterward, Pallas re-transcribes the recording so you can play back the audio alongside clean captions.

Set it up under **tap Pallas at the top of the chat › Phone Calls**.

### Main Chat, Tasks, Interactive Cards & Projects

- **Main Chat**: one continuous conversation across days. When it gets long, Pallas starts a new segment carrying a summary, plan mode, and open goals forward. Long-running work moves to the background so Main Chat stays ready to talk. Swipe right on any message to reply, swipe left to see timestamps, and slide open the sidebar for Rooms and separate chats (long-press **+** for an **Incognito Chat** that Pallas won't remember).
- **Interactive Cards & Projects**: streaming cards lay out sliders, pickers, sortable lists, tables, charts, maps and routes, timers, and live prices right inside chat — touch to adjust and submit. Multi-day work saves into **Projects** so you can pick it up from any conversation.
- **Tasks**: one place for everything in flight — items waiting for your tap or answer sit at the top, followed by staged progress with timings, a quick field to hand off work now or schedule an automation, pauseable **Automations**, and complete searchable results.
- **Identity & Memory**: edit Pallas's **Personality** in your own plain words (applied on the very next message), inspect or edit **About You** and **Know-How**, and tap **Don't Remember This** on any message.

### Built-in web browser & Cloud Tasks

> “Find the return form on this store’s website and fill it in for my last order.”

Pallas opens pages in its built-in browser on your own network, clicks, fills forms, uploads files, and shows live progress in chat. Tap **Take Over** anytime and **Hand Back to Pallas** when done; sign in yourself with iOS AutoFill (on Mac, assistants also support isolated sessions and per-site Chrome cookie import).

For one-off or scheduled monitoring on public web pages that must run even while your phone is off or offline, Pallas supports **Cloud Tasks** ("Hand to the cloud") with an explicit native confirmation card and budget caps.

### Built-in Python, local Linux & offline mini apps

<img src="assets/local-terminal.webp" width="360" alt="The Pallas cat typing at a phone terminal">

- **Built-in Python & documents**: Python runs directly inside the app (5–7× faster) and creates or edits Word (`.docx`), PowerPoint (`.pptx`), and Excel (`.xlsx`) files without booting Linux. Pallas also reads PDFs natively and understands attached videos and audio excerpts.
- **Local ARM64 Linux VM**: when bash is needed, Pallas boots an in-process ARM64 Linux VM (QEMU interpreter, no JIT or jailbreak) with a Rust command daemon and snapshot resume. Includes bash, Python 3.12, Node 24, npm, curl, git, ripgrep, pandas, NumPy, Matplotlib, DuckDB, PyArrow, and Polars.
- **Charts & offline mini apps**: replies render Mermaid diagrams, KaTeX math, charts, and interactive mini apps with two-way data flow. **Library › Outputs** gathers files and mini apps from every conversation and opens them offline.
- **On-device offline models**: download quantized models under **Settings › Models › On-Device Models** to chat offline without sending prompts to a cloud provider.

### Calendar, reminders, Shortcuts & automations

With permission, Pallas queries Calendar and Contacts, creates events and reminders, prepares SMS or email drafts, saves images and videos to Photos, and runs your existing Shortcuts.

Schedule recurring **Automations** directly from chat or the Tasks page. Paired with a Shortcuts automation, tasks start on time even when the phone is locked; otherwise iOS notifies you or runs them in the background when allowed. Pause or resume anytime, view run history, and edit **How-To Notes** Pallas follows on future runs.

### Connect to a remote DSH host & SSH

Switch to a computer running `dsh web` or connect over SSH from **My Devices** to work directly with a remote host's shell, files, plugins, and skills, or open a built-in SSH terminal. If your desktop host runs a control tool such as [open-computer-use](https://github.com/iFurySt/open-computer-use), you can drive desktop apps from a remote chat as well.

## More features

- **Unified permissions**: choose one permission tier across iOS and Mac under **Settings › Permissions**, with two optional **Allow Automatically** switches (automatically disabled whenever other people join a Room). Revoke past approvals anytime in **Decision History**.
- **MCP & Skills right in chat**: add, sign in to via web OAuth, and manage MCP servers in chat or **Settings › Permissions › MCP**. Import `SKILL.md` skills from a GitHub link, pasted text, file, or folder, or browse **Plugin Market** under **Pallas's page › Extensions**.
- **Education Edition**: optional study mode (**Settings › General › Education Edition**) that guides students step-by-step with interactive tiered-hint cards and mastery tracking instead of handing out answers.
- **Siri, Shortcuts, widgets & Live Activities**: Siri, Shortcuts, the Action button, and new automations target Main Chat by default; press-to-talk and background continuation are available from iOS 26.
- **Search, storage, sharing & replay**: search every day of Main Chat in Library, manage space under **Storage**, export conversations as text, images, Markdown, offline HTML, or encrypted share links, and continue any replay in a new chat.
- **Built-in guide & accessibility**: ask Pallas anytime where a feature lives, or open the quick guide under **Settings › About**. Full Dynamic Type scaling and 11 interface languages.
- **Activity Review**: records screen text during a session so Pallas can review what you did and where you got stuck in a new chat.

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
