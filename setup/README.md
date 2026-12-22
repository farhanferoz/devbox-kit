# Set up a box you can leave working

One command prepares a Linux machine that you reach over ssh. Your coding assistant keeps running there when
you close your laptop, and you can pick the session up on your phone. It works with Claude Code, Antigravity
and Codex.

## What you need

- A Linux machine that you reach over ssh with your own account. The machine must be able to open web pages.
  Nothing has to reach it from the internet. It needs `git`, `curl` and systemd, which Ubuntu Server has.
- Your own plan for the assistant. Claude's phone access needs a Pro, Max, Ultra, Team or Enterprise plan.
- The assistant's app on your phone, or a browser.

## On the machine

```bash
git clone https://github.com/farhanferoz/devbox-kit ~/dev/devbox-kit
cd ~/dev/devbox-kit/setup
./setup.sh install
```

The command asks which assistant you use and installs it from its maker's own installer, in your home folder.
You then do two things yourself:

1. **Sign in.** The assistant prints a link. Open it on any device and sign in with your own account.
2. **Answer two questions** (Claude only): whether you trust the project folder, and whether to enable Remote
   Control. Answer yes to both. Press Ctrl-C when it says it is connected, and the background service takes over.

The project folder is `~/projects/first`. Choose another one with `--project /full/path`, and choose the name
shown on your phone with `--name`. At the end you see one line for each step:

```
PASS  machine    x86_64, systemd user manager answers
PASS  session    shpool answers
PASS  linger     services keep running after you log out
PASS  assistant  /home/ada/.local/bin/claude, version 2.1.355 (Claude Code)
PASS  signin     signed in
PASS  phone      connected; open the Claude app, or claude.ai/code: look for "mybox"
```

`FAIL` and `WAIT` lines say what to do. Run the same command again afterwards. Finished steps are left alone.

An assistant's installer may tell you to add `~/.local/bin` to your `PATH`. On Ubuntu with bash, log out and in again
instead. With zsh, add `export PATH="$HOME/.local/bin:$PATH"` to `~/.zshrc`. The phone service reads `~/.profile`,
so variables that the assistant needs belong there.

## Every day

- **From your phone:** open the app and choose the name of your machine. For Claude, look in the Code tab.
- **From your laptop:** the `box` command opens a terminal session that survives a dropped connection. Steps 2
  and 3 of [session/README.md](../session/README.md) set it up. `./setup.sh install` has already done step 1.
- **Is everything all right?** `./setup.sh check`
- **Stop phone access:** `./setup.sh off`. The assistant, its sign-in and your files stay. Phone access stays off until
  you run `./setup.sh install --phone`.
- **Change the assistant:** `./setup.sh install --assistant codex`. Phone access moves to the new one.

Someone who can open your account with the assistant can run commands on this machine through phone access. Protect
that account with two-step sign-in, and turn phone access off when you do not use it.

## The three assistants

| | Phone access | Tested here |
|---|---|---|
| Claude Code | its Remote Control, kept running by a service this command writes | on a clean Ubuntu 24.04: set-up, phone link, reboot |
| Antigravity | its own background service, `agy remote-control start` | on a clean Ubuntu 24.04: set-up and phone link |
| Codex | `codex remote-control`, which its maker marks experimental. Pair the phone with `codex remote-control pair` | installation only, up to the sign-in. **Phone access is not tested by us** |

## Extras

[clipboard/](../clipboard/README.md) copies text and pastes screenshots between the machine and your laptop.
[voice/](../voice/README.md) lets Claude Code use your laptop's microphone.
[ccage](https://github.com/farhanferoz/ccage) gives each project its own Claude Code settings and saves its state
before the context fills up. Each has its own installer, and none is needed for the steps above.

## For your agent

An agent can do all of this except the sign-in and the two questions. Give it [FOR_AGENTS.md](FOR_AGENTS.md).

## Tests

`python3 -m pytest setup/tests/test_setup.py` needs no network and changes nothing on your machine.
`setup/tests/clean_machine.sh` runs the real command in a fresh Ubuntu container, and needs Docker.
