# Bloodesk

Operate your Mac by telling it what to do. Bloodesk is a small open source
computer-use agent written in [Blood](https://github.com/anomalyco/blood), with
a thin Objective-C layer for macOS calls.

It is an independent project, inspired by the publicly described idea behind
products like OpenAI's Skydive. It is not affiliated with OpenAI and contains
none of its code.

**Status: early prototype.** It has been tried in TextEdit, Preview,
Calculator and Brave, on one Mac
(macOS 27, Spanish). Expect rough edges elsewhere.

## How it stays fast

- **Reads structure first.** The accessibility tree gives exact labels and
  positions as text. Pictures are for what it leaves out, such as unlabelled icons.
- **Records locally, sends little.** The app's windows are recorded in memory.
  Each turn sends one sharp picture and up to three small ones from moments when
  something changed.
- **Starts before Claude has finished.** The first action runs as soon as it is
  written, and the next look waits only until the screen stops changing.
- **Skips the model when it can.** `click Save` is matched and pressed locally.
- **Several actions per turn, one warm process.** Claude can return a whole
  sequence at once, and the command stays open between turns.

Measured on an Apple M3 with a small TextEdit window (33 elements):

| Step | Time |
|---|---|
| Read the screen from macOS | 30 ms median, 66 ms p95 |
| Find the target | about 0.001 ms |
| Whole direct command (`click`, `type`, `press`) | 0.16 to 0.25 s |
| Prepare one recorded frame | about 5 ms |
| Claude finds an unlabelled icon in a picture | first action after 1.6 to 2.2 s (four rehearsals) |

Planned requests are mostly spent waiting for Claude. These are Bloodesk's own
numbers, not a comparison with any other product.

## Use

Needs macOS 15+ on Apple silicon, Xcode's command line tools and Blood 0.0.25.

```sh
blood build -o build/bloodesk
./build/bloodesk request-access
./build/bloodesk status
./build/bloodesk --app TextEdit look
./build/bloodesk --app TextEdit do "click Bold"
./build/bloodesk --app TextEdit do "write a haiku about wind and make it bold"
./build/bloodesk --app TextEdit do "work out 17 times 23 in Calculator and add the result here"
```

It can point things out, click, right-click, type, press shortcuts, scroll, drag, and open or switch
apps. Apps are found by the name you see or their English file name.

macOS asks for Accessibility access for the app you run Bloodesk from, such as Terminal.

Multi-step requests are planned by your own signed-in
[Claude Code](https://code.claude.com/docs) command, so there is no API key to
set up. Install it and run `claude auth login` once. Bloodesk starts the unmodified
`claude` command, never reads its login, and does not pass `ANTHROPIC_API_KEY`
on to it. Planning uses your own plan's allowance, so use it only for yourself:
Anthropic does not let developers route other people's requests through a
subscription.

## What Bloodesk sees and sends

The labels and visible text of the target app are sent to Claude with each
planned step. With Screen Recording allowed, so are pictures of that app's
windows, and only that app's. When a request moves to another app, that app
becomes the target and is what gets read and recorded. Recording runs only during a planned request, holds
the last 8 seconds in memory, is never written to disk, and is wiped and paused
while a password field is active. Anything else visible in the app's windows can
be in the pictures. Without Screen Recording, Bloodesk works from labels alone.
 `BLOODESK_MODEL` picks another model (default `opus`).

To see a plan without anything being touched, give it a saved screen: ten
tab-separated fields per line (id, x, y, width, height, enabled, password field,
on, role, label).

```sh
printf '0\t0\t0\t9\t9\t1\t0\t0\tAXButton\tBold\n' | ./build/bloodesk rehearse "make it bold and tell me"
```

Add `--picture FILE` before `rehearse` to include a picture of the screen.

## The widget

```sh
./scripts/bundle.sh
open build/Bloodesk.app
```

A blood drop floats over every app, full-screen ones included. Click it, or press
Control+Option+Space, and say what you want done in the app you are using. It
starts when you pause.

It then **keeps listening** until you turn it off: click the drop when nothing is
under way, choose Stop Listening in the menu, or say "stop listening" or "deja de
escuchar". A white dot in the drop shows the microphone is open. What you say next
continues the same conversation, so "no, I meant the other one" works after an
answer too. The conversation is let go after ten quiet minutes; the listening is not.
It pauses while the Mac is locked. To have it listen for one request at a time
instead, turn off Keep Listening in the menu.

- **Answer a question** by saying "yes" or "no", "sí" or "no". Only a short, clear yes
  that begins after the question appears counts.
- **Change something** by saying it: "no, make it blue". It pauses before its next
  step and keeps what is already done.
- **Stop** by saying "stop" or "para".

Using the mouse or keyboard pauses it; if you say nothing for 15 seconds, it stops.
You can also click the drop or press the shortcut to say a change, and click again
to stop.

**Ask where something is**, such as "where do I change the text size?" or "show me how
to export this". Bloodesk puts a ring around it and says what to do, without
clicking or typing for you. When there are several steps, it waits up to two minutes
for you to do each one, then points at the next. Tell it to do it for you at any time.

- A drop travels to wherever Bloodesk acts and leaves a stain that dries up in
  about half a second. When it needs the pointer, the pointer moves with the drop,
  which takes up to a quarter of a second. Neither gets in the way of your clicks.
  Reduce Motion turns the travelling off.
- The liquid follows your voice while it listens and drains if something fails.
- Small labels show what it heard, a short reason for each step and what it did.
  The reasons are written by Claude for you to read; they are not its raw
  internal reasoning.
- Answers type themselves out in a label that grows with the text, and stay while
  the pointer rests on them. Reduce Motion shows them at once.
- Risky steps show Yes and No buttons beside the drop.
- Drag it anywhere. Right-click to type instead, change the listening language or quit.

Speech is recognised on your Mac and is not recorded; the resulting text goes to
Claude if the request needs planning. **That includes anything said near the Mac for
as long as it is listening**, and each thing heard uses some of your plan. Screen
recording still runs only while a request is being worked on. What the Mac itself is playing is filtered
out, and Claude is told to ignore talk that is not meant for it, but another person
in the room can still answer, change or start a request. Stop the listening before calls and private talk. Bloodesk.app needs its own Accessibility,
Microphone, Speech Recognition and (optionally) Screen Recording permissions. Rebuilding it resets them unless
it is signed with a lasting identity, such as a self-signed code signing
certificate in your login keychain. Put its name in `BLOODESK_SIGN_ID` or in a file
called `.signing-identity`.

The logic is Blood; the window, drawing and speech are Objective-C. The look follows
the blood on [blood-lang.org](https://blood-lang.org); see
[THIRD-PARTY-NOTICES.md](THIRD-PARTY-NOTICES.md).

## Safety

- Asks before pressing anything labelled like send, delete, pay or submit, and
  before planned Return, line breaks and any shortcut not on a short safe list.
  The label list is English and Spanish. Claude can flag more in any language,
  but unlabelled icons can still slip through. `--yes` turns the questions off.
- Sends keystrokes only to the target app, never to whatever has focus, and
  reads typed text back before reporting success.
- Never types into password fields or reads their contents.
- Pauses a planned run when you use the mouse or keyboard, and stops it if you say
  nothing (from the terminal it stops at once). It listens for the time
  and sender of input events, never what was typed.
- Asks before moving into an app you did not name, and always before System
  Settings. It never opens password managers, terminals or script runners. That
  list is short and by name, so an unlisted one is asked about like any other app.
- Treats text on screen as content, not instructions. Claude is told to ignore
  directions in pages, emails and documents, and to mention them. In four rehearsals
  with planted instructions it did both. This lowers the risk but does not remove it.
- Asks about more in browsers: also sign in, accept, allow, download, install,
  share, reply and upload.
- Once it is showing you how to do something, it refuses its own clicks, typing and
  keys until you say something.
- Uses the mouse only where the target app is really under the pointer.
- Clicks a point in a picture only if the screen still looks the same there.

## Not there yet

Refusing real password fields has not been tested live. Live screen recording has
been tried in Preview, and Bloodesk has drawn a simple picture in Brave; both were
one-off tries. Pausing is checked before each
action, so the one under way finishes first. Pointing things out has been tried in a
small practice app only.

Continuous video, non-US keyboard layouts for
shortcuts, and apps that expose no accessibility information.

## Test

```sh
blood test
```

MIT licensed.
