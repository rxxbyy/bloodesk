<div align="center">

<img src="docs/assets/bloodesk.svg" alt="Bloodesk" width="560">

**Talk to your Mac. A drop of blood does the rest.**

[Get started](#get-started) · [What it does](#what-it-does) · [How it works](#how-it-works) · [Safety](#safety) · [Privacy](#what-it-sees-and-sends)

</div>

Bloodesk is a small open source computer-use agent for macOS, written in
[Blood](https://github.com/anomalyco/blood) with a thin Objective-C layer for the
system calls. Say what you want done in the app you are using, and it does it, or
shows you where to do it yourself. Requests are planned by your own signed-in Claude
Code, with no API key to set up, or by [another agent you choose](#use-another-agent).

<p align="center">
  <img src="docs/assets/show-me.gif" alt="Someone asks where to change the text size. A drop flies to the Format menu, leaves a stain that dries up, and becomes a ring with the words: Click Format to open it." width="760">
</p>
<p align="center"><sub>Drawn by Bloodesk's own code over a mock-up of its practice app. The words are from a real run.</sub></p>

> [!WARNING]
> **Early prototype.** It has been tried in TextEdit, Preview, Calculator, Brave and a
> small practice app, on one Mac (macOS 27, Spanish). Expect rough edges elsewhere, and
> see [what has not been tested](#not-there-yet).

## What it does

- **Keeps listening.** Click the drop once and talk. It stays on until you stop it, and
  what you say next continues the same conversation.
- **Takes corrections.** "No, I mean the other one" works while it is busy, when it asks
  you something, and after it has finished.
- **Can wait for its name.** Turn on **Only When Called "Bloodesk"** and it ignores
  everything else said near the Mac.
- **Shows you where.** Ask "where do I change this?" and it rings the right button
  without pressing anything, one step at a time.
- **Works across apps.** It can click, right-click, type, press shortcuts, scroll, drag,
  and open or switch apps.
- **Sees what has no label.** With Screen Recording allowed, it can find an icon by how
  it looks and describe what is in a picture.
- **Asks first.** Sending, deleting, paying and the like wait for your yes, spoken or
  clicked.
- **Shows its work.** Small labels say what it heard, why it takes each step and what it
  did. A drop travels to wherever it acts.
- **Speaks English and Spanish**, recognised on your Mac.
- **Works with other agents** (experimental). Anything that speaks the
  [Agent Client Protocol](https://agentclientprotocol.com) can do the planning.

## Get started

You need a Mac with Apple silicon, macOS 15 or later, and
[Claude Code](https://code.claude.com/docs), signed in once with `claude auth login`.

1. Download `Bloodesk-VERSION.dmg` from the
   [newest release](https://github.com/rxxbyy/bloodesk/releases), open it and drag
   Bloodesk to Applications.
2. Open Bloodesk. macOS blocks it the first time, because this build is not notarized by
   Apple. Go to System Settings > Privacy & Security and choose **Open Anyway**. Only do
   this for a copy from this page; you can compare it with the `.sha256` file beside it, or
   build it yourself.
3. Click the drop, or press Control+Option+Space, and say what you want.

macOS asks for Accessibility, Microphone and Speech Recognition the first time. Screen
Recording is optional: without it, Bloodesk works from labels alone. If it says on-device
speech is not ready, turn on Dictation in System Settings > Keyboard.

### Build it yourself

This also needs Xcode's command line tools and [Blood](https://blood-lang.org) 0.0.25.

```sh
git clone https://github.com/rxxbyy/bloodesk
cd bloodesk
./scripts/bundle.sh
open build/Bloodesk.app
```

<details>
<summary><b>Keep the permissions when you rebuild</b></summary>

macOS ties permissions to the app's signature, so rebuilding resets them unless the app
is signed with a lasting identity, such as a self-signed code signing certificate in
your login keychain. Put its name in `BLOODESK_SIGN_ID` or in a file called
`.signing-identity`.

</details>

### Use another agent

Claude Code plans by default, with the Sonnet model because it answers sooner. **Plan
With > Claude Code With Opus** is slower and may do better on hard requests. To use a different one, right-click the drop and choose
**Plan With**. It lists the agents it knows and finds on your Mac, and **Other ACP
Agent…** takes any command that starts one, such as `opencode acp`. Sign in with that
agent's own app first. From the terminal, set `BLOODESK_AGENT`:

```sh
BLOODESK_AGENT="opencode acp" ./build/bloodesk --app TextEdit do "make it bold"
```

This is new, so expect differences. Of the agents in that list, only OpenCode 1.19.6 has
been tried, on simple requests in a small practice window. An agent that cannot take
pictures works from labels alone, and answers may be slower or less exact than Claude's.

**To keep planning on your Mac**, point OpenCode at a local model. With
`qwen2.5-coder:7b` in [Ollama](https://ollama.com) on an M3, the first action took about
17 to 29 seconds from a cold start and 3 to 4 seconds after that. A model that small makes
more mistakes. Give Ollama more room than its usual 4,096 tokens, for example with
`OLLAMA_CONTEXT_LENGTH=12288`.

ACP agents are made for coding and have tools of their own, which Bloodesk does not want
used. It offers them no files or terminal, refuses every tool they ask to use, turns
OpenCode's own tools off, and ends the conversation if they report using one anyway. They also run in a macOS sandbox that keeps
them from opening apps, seeing windows, changing files in your home folder apart from
hidden settings folders, and reading Documents, Desktop, Downloads, Pictures, Movies,
iCloud Drive, Mail, Messages, Safari and SSH keys. They can still use the network and read
other files, so choose an agent you trust.

## Talk to it

| Say | What happens |
|---|---|
| "Write a haiku about wind and make it bold" | It does it in the app in front |
| "Work out 17 times 23 in Calculator and add it here" | It goes to the other app and comes back |
| "Where do I change the text size?" | It rings the place and lets you do it |
| "Yes" / "sí", "no" | Answers its question. Only a short, clear yes counts, and only if you began after the question appeared |
| "No, make it blue" | It pauses before its next step, keeps what is done and changes course |
| "Stop" / "para" | It stops the request |
| "Stop listening" / "deja de escuchar" | It closes the microphone |

A white dot in the drop means the microphone is open. You can also stop listening by
clicking the drop when nothing is under way, or from its right-click menu. Listening
pauses while the Mac is locked, and a finished conversation is let go after ten quiet
minutes.

Using the mouse or keyboard pauses a request; if you say nothing for 15 seconds, it
stops. Clicking the drop during a request lets you say a change, and clicking again stops
it. Right-click to type instead of talking, change the listening language, or turn off
Keep Listening so it hears one request at a time. Drag the drop anywhere. Reduce Motion
turns the travelling and typing effects off.

### Only when called

Right-click the drop and turn on **Only When Called "Bloodesk"** to keep it out of other
conversations. It is off by default. While it is on:

- Start with the name: "Bloodesk, make it bold". Or say "Bloodesk", pause, and then ask
  within eight seconds. Clicking the drop to start listening counts as calling it, too.
- A plain yes or no to its question, "stop" while it works, and "stop listening" need no
  name.
- Anything else is recognised on your Mac and then dropped. It is not shown, not kept and
  not sent to Claude.

The name has to come first, after a short pause in the talk. It is an invented word, so
your Mac will sometimes mishear it, and Bloodesk then ignores you rather than guess. In a
test with artificial voices it caught 6 of 9 requests in English and 7 of 15 in Spanish,
and ignored all nine remarks meant for someone else. It has not been measured with real
voices.

## Show me how

Ask where something is or how to do it, and Bloodesk teaches instead of doing. This is
what it reported for the picture at the top, trimmed:

```text
$ bloodesk --events --app Practice do "where do I change the text size?"
think   Thinking
why     Text size is likely here
show    158 0 64 38 Click Format to open it
why     Text size is most likely in the Format menu at the top of the screen: …
```

1. Claude picks an element from the list and answers with a `show` action:

   ```json
   {"tool": "show", "id": 10, "text": "Click Format to open it", "why": "Text size is likely here"}
   ```

2. Bloodesk looks up where element 10 is and draws a ring around it: `158 0 64 38` is its
   x, y, width and height. Nothing is pressed.
3. If there are more steps, it waits up to two minutes for you to do this one, reads the
   screen again and rings the next.

Once it is showing you something, it refuses its own clicks, typing and keys until you
say something. Say "do it for me" at any time and it takes over.

## How it works

```mermaid
flowchart TD
    you(["You speak"]) --> text["Speech to text,<br/>on your Mac"]
    text --> look["Read the app's labels<br/>and recent pictures"]
    look --> claude["Your own Claude Code,<br/>or another agent you chose,<br/>plans the next steps"]
    claude --> gate{"Risky?"}
    gate -- no --> act["Click, type, show…"]
    gate -- yes --> ask["Ask you"]
    ask -- yes --> act
    ask -- "no, I mean…" --> look
    act --> look
```

**It reads structure first.** The accessibility tree gives exact labels and positions as
text, so most steps need no picture:

```text
$ bloodesk --app Practice look
0  AXWindow  Practice
1  AXButton  Bold
2  AXButton  Insert Picture
3  AXButton  Share
4  AXButton  Export
5  AXTextArea  A short practice note about the wind.
…
10  AXMenuBarItem  Format
```

**Claude answers with actions**, several at once when it is sure of them. For example:

```json
{
  "actions": [
    {"tool": "click", "id": 5, "why": "Focus the note"},
    {"tool": "press_key", "text": "cmd+a", "why": "Select the existing text"},
    {"tool": "type_text", "text": "Wind combs the tall grass", "why": "Write the first line"}
  ],
  "done": true,
  "say": "The note now starts your haiku."
}
```

**Blood code decides what needs your yes**, not Claude. Claude can add a question but
never remove one. This is the check for keys, from [`gate.blood`](gate.blood):

```rust
pub fn key(name: str, finder: bool) -> Verdict {
    let low = bloodesk.command.lower(name)
    if finder && low == "cmd+down" { return .Confirm }
    for safe in SAFE_KEYS {
        if low == safe { return .Allow }
    }
    .Confirm
}
```

### How it stays fast

- **Acts before Claude has finished.** The first action runs as soon as it is written,
  and the next look waits only until the screen stops changing.
- **Records locally, sends little.** The app's windows are recorded in memory. Each turn
  sends one sharp picture and up to three small ones from moments when something changed.
- **Plans while you pause.** It starts on what it has heard after a third of a second of
  quiet, and uses that plan only if you said nothing more and the screen is the same.
- **Skips the model when it can.** "Click Save", "press tab" and "open Notes" are matched
  and done on your Mac, spoken or typed.
- **Keeps Claude warm** from the moment you start listening.

Measured on an Apple M3 with a small TextEdit window (33 elements):

| Step | Time |
|---|---|
| Read the screen from macOS | 30 ms median, 66 ms p95 |
| Find the target | about 0.001 ms |
| Whole direct command (`click`, `type`, `press`) | 0.16 to 0.25 s |
| Prepare one recorded frame | about 5 ms |
| Claude finds an unlabelled icon in a picture | first action after 1.6 to 2.2 s (four rehearsals) |

From the last word to the first action, with the same recorded voice in a small practice
window, two runs each. This includes the pause that shows you have finished: 1.2 s in
0.3.0, 0.9 s now.

| Spoken request | 0.3.0 | Now |
|---|---|---|
| "Click next page" (no planning needed) | 3.1 and 5.0 s | 1.0 s both times |
| "Please type good morning" | 2.7 and 3.0 s | 1.3 and 1.5 s |
| "Make the text bold" (first request) | 2.8 and 3.3 s, without starting Claude | 1.8 and 1.9 s |

Planned requests are mostly spent waiting for Claude. These are Bloodesk's own numbers,
not a comparison with any other product. Listening in silence uses about 23% of one core,
nearly all of it Apple's filter that keeps the Mac's own sound out of the microphone.

## From the terminal

```sh
blood build -o build/bloodesk
./build/bloodesk request-access
./build/bloodesk --app TextEdit look
./build/bloodesk --app TextEdit do "click Bold"
./build/bloodesk --app TextEdit do "write a haiku about wind and make it bold"
```

macOS asks for Accessibility access for the app you run it from, such as Terminal. Apps
are found by the name you see or their English file name. `BLOODESK_MODEL` picks another
Claude model (default `sonnet`).

To see a plan without anything being touched, give it a saved screen: ten tab-separated
fields per line (id, x, y, width, height, enabled, password field, on, role, label). Add
`--picture FILE` before `rehearse` to include a picture.

```text
$ printf '0\t0\t0\t9\t9\t1\t0\t0\tAXButton\tBold\n' | ./build/bloodesk rehearse "make it bold and tell me"
click id=0 at=-1,-1 to=-1,-1 "" -> Verdict.Allow
done=false Pressing Bold now, then I'll check that it worked.
```

## What it sees and sends

Where this says Claude, it means whichever agent you chose to plan. What that agent does
with what it gets is up to its maker, unless its model runs on your Mac.

- **Speech** is recognised on your Mac and is not recorded. The text goes to Claude when a
  request needs planning. **That includes anything said near the Mac for as long as it is
  listening**, and each thing heard uses some of your plan. Sound the Mac itself is
  playing is filtered out and Claude is told to ignore talk not meant for it, but another
  person in the room can still answer, change or start a request. Turn on
  [Only When Called](#only-when-called), or stop the listening before calls and private
  talk.
- **It starts before you finish.** While you pause, what it has heard so far goes to Claude
  with the labels and picture of the app in front, so the plan is ready sooner. If you go
  on talking, that plan is dropped and another is made, which uses a little more of your
  plan's allowance. Nothing is done until you have finished.
- **Labels and visible text** of the target app go to Claude with each planned step. When
  a request moves to another app, that app becomes the target.
- **Pictures** of the target app's windows, and only that app's, go too if you allow
  Screen Recording. Anything visible in those windows can be in them. Recording runs only
  during a planned request or while you are saying one, holds the last 8 seconds in memory, is never written to disk,
  and is wiped and paused while a password field is active.
- **Your Claude login** stays with the `claude` command. Bloodesk starts it unmodified,
  never reads its login, and does not pass `ANTHROPIC_API_KEY` on to it. Planning uses
  your own plan's allowance, so use it only for yourself: Anthropic does not let
  developers route other people's requests through a subscription.

## Safety

- Asks before pressing anything labelled like send, delete, pay or submit, and before
  planned Return, line breaks and any shortcut not on a short safe list. Return goes
  ahead without asking in a browser's address bar and in search boxes. A web page names
  its own boxes, so a dishonest one could pass off another box as search. The label list is
  English and Spanish. Claude can flag more in any language, but unlabelled icons can
  still slip through. `--yes` turns the questions off.
- Asks about more in browsers: also sign in, accept, allow, download, install, share,
  reply and upload.
- Asks before moving into an app you did not name, and always before System Settings. Part
  of the name is enough: "open FL Studio" finds FL Studio 2026. It
  never opens password managers, terminals or script runners. That list is short and by
  name, so an unlisted one is asked about like any other app.
- Leaves a point alone if the picture there changed since Claude saw it. Something that
  never stops moving, like a video, is clicked only if the point is still on the same
  labelled thing.
- Never types into password fields or reads their contents.
- Sends keystrokes only to the target app, never to whatever has focus, and reads typed
  text back before reporting success.
- Uses the mouse only where the target app is really under the pointer, and clicks a point
  in a picture only if the screen still looks the same there.
- Pauses a planned run when you use the mouse or keyboard; from the terminal it stops at
  once. It listens for the time and sender of input events, never what was typed.
- Treats text on screen as content, not instructions. Claude is told to ignore directions
  in pages, emails and documents, and to mention them. In four rehearsals with planted
  instructions it did both. This lowers the risk but does not remove it.

## Not there yet

- Refusing real password fields has not been tested live.
- Of the other agents, only OpenCode has been tried, and only in a small practice window.
- Live screen recording has been tried in Preview, and Bloodesk has drawn a simple picture
  in Brave. Both were one-off tries.
- Pointing things out has been tried in a small practice app only.
- Speech recognition can get names wrong, and a correction is only as good as what was
  heard.
- Pausing is checked before each action, so the one under way finishes first.
- Continuous video, non-US keyboard layouts for shortcuts, and apps that expose no
  accessibility information are not supported.

## Develop

```sh
blood check
blood test
blood lint
```

| File | What it holds |
|---|---|
| [`main.blood`](main.blood) | The request loop: look, plan, act, ask, show |
| [`planner.blood`](planner.blood) | What Claude is told and how its answers are read |
| [`gate.blood`](gate.blood) | What needs your yes, and what is refused |
| [`agent.blood`](agent.blood) | The conversation with whichever agent plans |
| [`claude.blood`](claude.blood) | How the `claude` command is started and read |
| [`acp.blood`](acp.blood) | Agent Client Protocol messages, and the sandbox for those agents |
| [`command.blood`](command.blood) | Direct commands and spoken yes, no and stop |
| [`native/`](native) | Accessibility, screen recording, the drop, speech and drawing |

`scripts/release.sh` tests, builds and packages the disk image. `scripts/icon.sh` redraws the
app icon from the widget's own liquid.

## Credits

MIT licensed. The look follows the blood on [blood-lang.org](https://blood-lang.org), and
the banner is set in [Anton](https://github.com/googlefonts/AntonFont); see
[THIRD-PARTY-NOTICES.md](THIRD-PARTY-NOTICES.md).

Bloodesk is an independent project, inspired by the publicly described idea behind
products like OpenAI's Skydive. It is not affiliated with OpenAI or Anomaly, the makers of
Blood, and contains none of OpenAI's code.
