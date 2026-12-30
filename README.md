<h1 align="center">Pallas Agent</h1>

<p align="center">
  <b>Breaking two walls — the app wall and the device wall — so you can actually use AI with your own context to get things done.</b><br>
  <a href="https://pallas-agent.com/">Website</a> · <a href="https://testflight.apple.com/join/73Pbt1su">Join the TestFlight beta</a> · <a href="https://pallas-agent.com/download/mac">Download for Mac</a> · <a href="https://pallas-agent.com/downloads/Pallas-Phone-Control-Installer.zip">Phone Control Installer (Mac)</a> · <a href="#turn-on-phone-control">Set up phone control</a> · <a href="README.zh-CN.md">简体中文</a>
</p>

Today your context is trapped: inside signed-in apps cloud agents can't enter (banking, messaging, pharmacy, carrier), and split across the phone in your pocket, the Mac at home, and the spare iPad in a drawer. So you end up acting as a courier between your own apps and devices — screenshotting, forwarding, and re-explaining your background to every AI.

**Pallas Agent** ([pallas-agent.com](https://pallas-agent.com/)) is the layer that breaks both walls: an agent that lives on your iPhone, iPad, and Mac, reads and acts inside your signed-in apps with your approval, relays work across your devices, and keeps your context in your hands — **swap the model, swap the device, never re-introduce yourself. Your accounts and context follow you; your agent follows your context.**

- **Further reading:** [vs. Cloud AI Agents](https://pallas-agent.com/compare/pallas-vs-cloud-agents) · [vs. Grok Bot & Meta Muse](https://pallas-agent.com/compare/pallas-vs-grokbot-and-muse) · [vs. Apple Shortcuts & Siri](https://pallas-agent.com/compare/pallas-vs-apple-shortcuts) · [vs. Standalone AI Calling Apps](https://pallas-agent.com/compare/pallas-vs-ai-calling-apps) · [Safety & privacy](https://pallas-agent.com/features/safety-and-privacy) · [Verified use cases](https://pallas-agent.com/use-cases/)

**iOS 0.5.4** · **Mac 0.1.13** · 2026-12-29 · iOS 18+ / macOS 13+ (Apple silicon)

<p align="center">
  <img src="assets/pallas-front.webp" width="900" alt="The Pallas cat facing forward against snowy mountains">
</p>

## See it break both walls

<table>
  <tr>
    <td align="center" valign="top" width="50%">
      <a href="assets/pallas-phone-demo-30s.mp4"><img src="assets/pallas-phone-demo-30s-cover.jpg" width="280" alt="Breaking the app wall: one message, four apps on a real iPhone"></a><br>
      <a href="assets/pallas-phone-demo-30s.mp4"><b>▶ Breaking the app wall (30s, real iPhone)</b></a><br>
      <sub>1 message, 4 apps · sped up, Chinese captions</sub>
    </td>
    <td align="center" valign="top" width="50%">
      <a href="assets/pallas-rooms-demo-en.mp4"><img src="assets/pallas-rooms-demo-en-cover.jpg" width="280" alt="Breaking the device wall: Mac Studio with 3 AIs and iPhone 17 Pro in one Room"></a><br>
      <a href="assets/pallas-rooms-demo-en.mp4"><b>▶ Breaking the device wall (58s, Mac + iPhone)</b></a><br>
      <sub>3 AIs on Mac Studio + iPhone 17 Pro · 4m 48s real time</sub>
    </td>
  </tr>
</table>

- **Breaking the app wall (30s):** One message on a real iPhone completes four chores back-to-back — sends a WeChat message, scrolls 10 TikTok videos and picks a favorite, summarizes the top 3 posts on X, and drafts a Vinted listing from the latest photos (catching that Vinted requires 3 photos, saving the draft, and suggesting a care-tag shot). Zero passwords shared with the cloud.
- **Breaking the device wall (58s):** Three specialist AIs on Mac Studio (**Iris**, **Owen**, **Mia**) and an **iPhone 17 Pro** work in the same Room — Iris sets the angle, the iPhone searches TikTok and Instagram Reels for buyer comments and sends back an Excel sheet, Owen ranks buyer intent, and Mia writes the reply draft. Total real time: 4m 48s.

---

## 1. Break the app wall

The errands that eat your day rarely have an API. They live inside the apps you're already signed into, on websites, and on the other end of a phone call.

### Act inside your signed-in iPhone apps

<img src="assets/phone-control.webp" width="360" alt="The Pallas cat tapping a note on a phone">

> “Create a note in Notes called Friday list and write ‘pick up the parcel at 3 pm.’”

Pallas opens apps, reads the screen, scrolls, types, and taps right on your iPhone — your passwords and Face ID never leave your device. Before opening an app, sending, deleting, or paying, it pauses for your approval by default; switch back to Pallas or lock the phone to stop immediately. Your paired Mac can also watch the screen live.

#### Turn on phone control

Phone control is an optional feature of the TestFlight build and needs a companion control component:

- **iOS / iPadOS 27 or later:** tap **Pallas at the top of the chat › Phone Control**, tap **Set Up**, and follow the steps on screen. Renewals happen automatically. Source: [pallas-phone-control](https://github.com/deemo0666/pallas-phone-control).
- **iOS / iPadOS 18–26 (or via computer):** install and auto-renew from **Pallas for Mac › Phone Control**, or [download the Mac installer](https://pallas-agent.com/downloads/Pallas-Phone-Control-Installer.zip) (free Apple Account signatures renew every 7 days).

Then tap **Try It** under **Phone Control** and check that the Calculator test passes. If you already use `dsh web`, you can also install it over USB via the [DSH plugin](https://github.com/deemo0666/pallas-iphone-dsh-plugin/blob/main/README.md#install-the-runner-on-the-iphone).

### Place real phone calls

<img src="assets/ai-phone-calls.webp" width="360" alt="A pixel-art Pallas cat holding a phone to its ear">

> “Call this restaurant and book a table for two on Friday night.”

Some errands don't even have an app — you just have to call. Pallas dials out from your Twilio number (or a company number set up by your admin), confirms who and why before ringing, shows live bilingual captions, lets you listen in, whisper instructions from chat, pull receipts from Photos mid-call, or tap to take over with your own voice anytime. Afterward, play back the recording alongside the transcript. Set up at **Pallas at the top of the chat › Phone Calls**.

### Fill web forms, and work with Apple apps & desktop windows

- **Built-in browser & Hand to the cloud:** Pallas opens pages on your own network, clicks, fills forms, and uploads files while you watch live in chat — tap **Take Over** anytime or sign in yourself with iOS AutoFill. For scheduled checks on public web pages while your phone is off, confirm **Hand to the cloud** and Pallas delivers the result on time.
- **System & desktop:** Works directly with Calendar, Reminders, Contacts, text/email drafts, Shortcuts, and Siri. On Mac, Pallas can also operate desktop apps in the background without stealing your screen.

---

## 2. Break the device wall

Each device handles chores on its own. Put them in a Room, and they relay.

### Encrypted Rooms across iPhone, iPad, and Mac

<img src="assets/device-link.webp" width="360" alt="A pixel-art Pallas cat connecting an iPhone, iPad and Mac">

> “Have my iPad in the study clean up this signup sheet, then use my Mac to convert this video to MP4. Send both results back here.”

Put your iPhone, iPad, and Mac into one encrypted Room — no computer required to start. Start a request on whichever device is in your hand: send heavy work to the Mac at home, send mobile-only apps to your iPhone, approve steps for another device right where you are, and let finished files flow straight back.

You can also invite other people by link — each joins with their own Pallas. When someone else @-mentions your Pallas, it only chats and never touches your files, devices, or personal memory.

### Pallas for Mac & remote computers

On Apple silicon Macs, Pallas adds a freeform canvas beside chat (mindmaps, full-screen decks, trend charts) and multiple independent assistants with their own memory and browsers. Turn on **Trial Mode** to hold outbound emails and texts for review before going live. You can also connect any remote `dsh web` host or SSH server under **My Devices**.

---

## 3. Keep your context in your hands

Swap the model, swap the device, never re-introduce yourself.

### One ongoing Main Chat, memory you own

- **Main Chat & Tasks:** Keep talking in one ongoing **Main Chat** that rolls forward with summaries as it grows; swipe right to reply, swipe left for timestamps. Everything in progress, waiting for your tap, or scheduled lives in **Tasks**.
- **Memory in plain sight:** Write Pallas's **Personality** in your own words (takes effect next message), edit or delete **About You** and **Know-How** anytime, or open an **Incognito Chat** when you don't want something remembered.
- **Interactive cards & Projects:** When tapping, dragging, or sorting beats typing a paragraph, Pallas puts an interactive card right in chat. Multi-day work saves into **Projects** so any conversation can pick it up.

### Real work on the device itself

<img src="assets/local-terminal.webp" width="360" alt="The Pallas cat typing at a phone terminal">

Clean spreadsheets, read and write Word / PowerPoint / Excel, read PDFs, watch videos you attach, and run Python or Linux right on your phone. Need a small tool you'll reuse? Ask Pallas to build an interactive offline mini app — saved under **Library › Outputs**. Your files stay on your device instead of being uploaded to someone else's cloud sandbox.

### Swap models freely, zero lock-in

Start without signing in to a Pallas account. Connect **ChatGPT**, **DeepSeek**, **Claude**, **Gemini**, **Apple Private Cloud Compute** (iOS 27+), your own API key, or download an offline model to chat right on your phone. Add skills, plugins, and MCP servers directly in chat. Also includes an optional **Education Edition** that coaches students step by step with tiered hints instead of handing out answers.

---

## Getting started

Install from [TestFlight](https://testflight.apple.com/join/73Pbt1su) (iPhone / iPad) or [download Pallas for Mac](https://pallas-agent.com/download/mac), pick a model, and start talking.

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
