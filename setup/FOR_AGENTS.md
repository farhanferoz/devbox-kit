# Setting up this box: instructions for an agent

Goal: `./setup.sh check` exits 0. Work on the box itself, as the person's own user, in `~/dev/devbox-kit/setup`
(missing? `git clone https://github.com/farhanferoz/devbox-kit ~/dev/devbox-kit`).
[README.md](README.md) is the same procedure written for people.

1. Ask which assistant the person has an account with: `claude`, `codex` or `antigravity`. Ask for the project folder
   and the name to show on the phone, or keep the defaults (`~/projects/first`, the machine's own name).
2. Preview: `./setup.sh install --assistant ASSISTANT [--project /full/path] [--name NAME] --dry-run`. The preview changes nothing. Show the person its `WOULD` lines.
3. Run the same command without `--dry-run`. Add `--no-phone` when the person does not want phone access.
4. Act on the exit code:

   | Exit code | Meaning | What to do |
   |---|---|---|
   | 0 | every step passes | report the `phone` line to the person and stop |
   | 1 | a step failed | follow the text of its `FAIL` or `[ERROR]` line, then repeat step 3 |
   | 2 | the command was typed wrongly | read the usage text it printed |
   | 3 | a person must act | give the person the command in the `WAIT` line, wait, then repeat step 3 |

5. After two failures of the same step with the same text, stop and show the person the line and the log it names.

Rules:

- Never sign in for the person, and never ask for a password, a code or a token. The commands in `WAIT` lines need a
  terminal that the person types in.
- Never use `sudo` for `setup.sh`. The one step an administrator may have to do is named in the `linger` line.
- An assistant's installer may ask for a line in `~/.bashrc`. Do not add one: on Ubuntu a new login finds the tool.
- Do not edit the service files. `./setup.sh install` writes them again when a choice changes.
- Codex phone access is experimental and untested here. Tell the person so before you turn it on.

## The steps

`./setup.sh steps` prints this table, and a test keeps the two the same.

| Step | What it gives | How it is checked | If it fails |
|---|---|---|---|
| `machine` | A Linux box with a systemd user manager, `curl`, `tar` and `sha256sum` | `systemctl --user show-environment` answers | Log in with ssh as yourself, not through `su` or `sudo`; install the named tool |
| `session` | Terminal sessions that outlive the connection (shpool) | Its user service runs and `shpool list` answers | `journalctl --user -u shpool -n 20` |
| `linger` | Your services keep running after you log out and start again after a reboot | `loginctl show-user` says `Linger=yes` | Ask an administrator to run `sudo loginctl enable-linger <you>` |
| `assistant` | The assistant's own command line tool, from its maker's installer | The tool prints its version | Run the installer the message names and read its output |
| `signin` | The assistant is signed in with your own account | The tool's own sign-in status | A person signs in: run the command the message prints, open the link it shows |
| `phone` | The assistant can be reached from your phone, also after a reboot | Its service runs and says it is connected (Codex: that it started) | Read the reason printed; at the first start a person answers two questions in a terminal |
