"""Behaviour tests for setup/setup.sh, with the system's own commands replaced by small stand-ins.

What only a real machine can show (the makers' installers, a sign-in, a reboot) is in clean_machine.sh.
"""

import os
import shutil
import stat
import subprocess
from pathlib import Path

import pytest

SETUP = Path(__file__).resolve().parent.parent / "setup.sh"
# Stand-ins for a box where everything is installed and signed in. systemctl keeps what runs in $STATE; a started phone
# service of Claude says $STATE/says into its log, as the real one does.
HEALTHY = {
    "uname": 'case "$1" in -s) echo Linux ;; -m) echo x86_64 ;; -n) echo testbox ;; esac',
    "systemctl": """shift; verb=$1; shift; mkdir -p "$STATE/runs"
units() { for u in "$@"; do case "$u" in -*) ;; *) echo "$u" ;; esac; done; }
case "$verb" in
    show-environment) cat "$STATE/environment" 2>/dev/null; exit 0 ;;
    is-active) [ -e "$STATE/runs/$1" ] && echo active || { echo inactive; exit 3; } ;;
    show) case "$*" in *TasksCurrent*) cat "$STATE/tasks" 2>/dev/null || echo 3 ;; esac ;;
    restart|start|enable) for u in $(units "$@"); do
        [ "$verb" != enable ] || case "$*" in *--now*) ;; *) continue ;; esac
        : > "$STATE/runs/$u"
        case "$u" in devbox-phone-claude*) cat "$STATE/says" > "$HOME/.local/state/devbox-kit/phone-claude.log"; [ ! -e "$STATE/dies" ] || rm "$STATE/runs/$u" ;; esac
        done ;;
    stop|disable) [ -e "$STATE/stuck" ] || for u in $(units "$@"); do rm -f "$STATE/runs/$u"; done ;;
esac""",
    "loginctl": "echo yes",
    "shpool": "exit 0",
    "claude": 'case "$1" in --version) echo "9.9.9 (Claude Code)" ;; esac',
    "codex": "echo codex-cli 9.9.9",
    "curl": "exit 22",
}
# The rest is the machine's own, and nothing else is on the PATH: an assistant installed here must not be found.
REAL = ["bash", "cat", "sed", "grep", "head", "tail", "mkdir", "rm", "rmdir", "cp", "id", "dirname", "mktemp", "tar", "sha256sum", "install", "seq", "sleep"]


class Box:
    """A home folder, the stand-ins and what runs."""

    def __init__(self, tmp: Path) -> None:
        self.home, self.bin, self.state = tmp / "home", tmp / "bin", tmp / "state"
        for folder in (self.home, self.bin, self.state, self.state / "runs"):
            folder.mkdir()
        for name in REAL:
            (self.bin / name).symlink_to(shutil.which(name))
        self.says("Connected")
        (self.state / "runs" / "shpool.socket").touch()

    def says(self, text: str, dies: bool = False) -> None:
        """What Claude's phone service writes at its next start, and whether it ends at once."""
        (self.state / "says").write_text(text + "\n")
        (self.state / "dies").touch() if dies else (self.state / "dies").unlink(missing_ok=True)

    def runs(self) -> set[str]:
        return {p.name for p in (self.state / "runs").iterdir()} - {"shpool.socket", "shpool.service"}

    def unit(self, assistant: str) -> Path:
        return self.home / f".config/systemd/user/devbox-phone-{assistant}.service"

    def __call__(self, *args: str, env: dict[str, str] | None = None, **stand_ins: str) -> subprocess.CompletedProcess[str]:
        """Run setup.sh; claude="exit 1" replaces a stand-in for this call, claude="" takes it away."""
        for name, body in (HEALTHY | stand_ins).items():
            tool = self.bin / name
            tool.unlink(missing_ok=True)
            if body:
                tool.write_text(f"#!/bin/bash\n{body}\n")
                tool.chmod(tool.stat().st_mode | stat.S_IXUSR)
        full = {"HOME": str(self.home), "STATE": str(self.state), "PATH": str(self.bin), "DEVBOX_SETUP_WAIT_S": "1", "LC_ALL": "C.UTF-8"} | (env or {})
        return subprocess.run([shutil.which("bash"), str(SETUP), *args], env=full, capture_output=True, text=True, stdin=subprocess.DEVNULL, timeout=30, check=False)


@pytest.fixture
def box(tmp_path: Path) -> Box:
    return Box(tmp_path)


def line(result: subprocess.CompletedProcess[str], step: str) -> str:
    """The check's one line for STEP."""
    return next(row for row in result.stdout.splitlines() if row.split()[1:2] == [step])


@pytest.mark.parametrize(
    ("args", "code", "says"),
    [
        (["install"], 2, "say which assistant"),
        (["install", "--assistant", "other"], 2, "unknown assistant"),
        (["install", "--assistant", "claude codex"], 2, "unknown assistant"),
        (["install", "--assistant"], 2, "needs a value"),
        (["install", "--assistant", "claude", "--name", "a'; reboot; '"], 2, "--name may hold"),
        (["install", "--assistant", "claude", "--project", "/tmp/a b"], 2, "--project must be"),
        (["install", "--assistant", "claude", "--project", "HOME"], 2, "cannot be your home folder"),
        (["off", "--dry-run"], 2, "goes with install only"),
        (["check"], 1, "nothing is set up here yet"),
    ],
)
def test_a_wrong_call_is_refused_and_writes_nothing(box: Box, args: list[str], code: int, says: str) -> None:
    """The name and the folder end up inside a service file, so nothing but plain characters may pass."""
    result = box(*[str(box.home) if a == "HOME" else a for a in args])
    assert result.returncode == code and says in result.stderr
    assert not list(box.home.iterdir())


def test_a_dry_run_says_what_is_missing_and_changes_nothing(box: Box) -> None:
    (box.state / "runs" / "shpool.socket").unlink()
    result = box("install", "--assistant", "claude", "--dry-run", shpool="", claude="", loginctl="echo no")
    assert result.returncode == 0
    assert [row.split()[1] for row in result.stdout.splitlines() if row.startswith("WOULD")] == ["session", "linger", "assistant", "signin", "phone"]
    assert not list(box.home.iterdir()) and not box.runs()


SIGNED_OUT = 'case "$1" in --version) echo 9.9.9 ;; *) exit 1 ;; esac'


def test_the_exit_code_tells_a_person_is_needed_from_a_fault(box: Box) -> None:
    """Signed out waits for a person (3); a fault elsewhere is a fault (1), whatever else waits."""
    waiting = box("install", "--assistant", "claude", claude=SIGNED_OUT)
    assert waiting.returncode == 3 and "claude auth login" in line(waiting, "signin") and line(waiting, "phone").startswith("WAIT")
    fault = box("check", claude=SIGNED_OUT, loginctl="echo no")
    assert fault.returncode == 1 and line(fault, "linger").startswith("FAIL") and line(fault, "signin").startswith("WAIT")


def test_connected_is_seen_in_a_long_log_and_running_alone_is_not_enough(box: Box) -> None:
    """The word stands at the top of a log of any length: a pipe into `grep -q` failed on exactly that."""
    box.says("Connected\n" + "more\n" * 100_000)
    assert box("install", "--assistant", "claude").returncode == 0
    box.says("starting")
    box("install", "--name", "again")
    alone = box("check")
    assert alone.returncode == 1 and "not connected yet" in line(alone, "phone")


@pytest.mark.parametrize("says", ["Error: Workspace not trusted.", 'Remote Control did not start: "Enable Remote Control?" got no answer.'])
def test_the_first_start_questions_are_handed_to_a_person(box: Box, says: str) -> None:
    """A service cannot answer them, so both must end in the command a person types."""
    box.says(says, dies=True)
    asked = box("install", "--assistant", "claude")
    assert asked.returncode == 3 and "remote-control --name testbox" in line(asked, "phone")


def test_a_shpool_that_only_answers_is_not_a_service(box: Box) -> None:
    """`shpool list` starts a server of its own, which dies with the login: only a running service passes."""
    (box.state / "runs" / "shpool.socket").unlink()
    assert "does not run as a service" in line(box("check", "--assistant", "claude"), "session")
    box("install", "--assistant", "claude")
    unit = box.home / ".config/systemd/user/shpool.service"
    assert f"ExecStart={box.bin}/shpool daemon" in unit.read_text()  # the one that is installed, not a second one


def test_a_shpool_service_somebody_else_made_is_left_alone(box: Box) -> None:
    (box.state / "runs" / "shpool.socket").unlink()
    mine = box.home / ".config/systemd/user/shpool.socket"
    mine.parent.mkdir(parents=True)
    mine.write_text("mine")
    assert box("install", "--assistant", "claude").returncode == 1 and mine.read_text() == "mine"


def test_phone_access_is_only_on_when_somebody_asked_for_it(box: Box) -> None:
    """Off stays off through every later run, until --phone; turning it off really stops what runs."""
    box("install", "--assistant", "claude")
    assert box.runs() == {"devbox-phone-claude.service"}
    box("install", "--no-phone")
    assert not box.runs() and not box.unit("claude").exists()
    box("install")
    assert not box.runs() and "switched off by choice" in line(box("check"), "phone")
    box("install", "--phone")
    assert box.runs() == {"devbox-phone-claude.service"}
    assert box("off").returncode == 0 and not box.runs()
    assert "switched off by choice" in line(box("install"), "phone")


def test_off_never_says_off_while_the_service_runs(box: Box) -> None:
    box("install", "--assistant", "claude")
    (box.state / "stuck").touch()
    stuck = box("off")
    assert stuck.returncode == 1 and "still runs" in stuck.stdout and box.unit("claude").exists()
    no_bus = box("off", systemctl="exit 1")  # as under su
    assert no_bus.returncode == 1 and "is off" not in no_bus.stdout
    assert line(box("check"), "phone").startswith("PASS  phone      connected")


def test_another_assistant_takes_the_phone_access_over(box: Box) -> None:
    box("install", "--assistant", "claude")
    assert box("install", "--assistant", "codex").returncode == 0
    assert box.runs() == {"devbox-phone-codex.service"} and not box.unit("claude").exists()


def test_codex_passes_only_with_a_server_and_never_claims_a_link(box: Box) -> None:
    result = box("install", "--assistant", "codex")
    assert result.returncode == 0 and "not tested by us" in line(result, "phone") and "connected" not in line(result, "phone")
    (box.state / "tasks").write_text("0\n")
    assert line(box("check"), "phone").startswith("FAIL")


def test_a_name_chosen_while_signed_out_reaches_the_service_later(box: Box) -> None:
    box("install", "--assistant", "claude", "--name", "first")
    box("install", "--name", "second", claude=SIGNED_OUT)
    assert "earlier name" in line(box("check"), "phone")
    assert box("install").returncode == 0 and "remote-control --name second " in box.unit("claude").read_text()


def test_the_services_go_where_systemd_looks_not_where_the_shell_points(box: Box) -> None:
    box("install", "--assistant", "claude", env={"XDG_CONFIG_HOME": str(box.home / "elsewhere")})
    assert box.unit("claude").exists() and not (box.home / "elsewhere").exists()
    (box.state / "environment").write_text(f"XDG_CONFIG_HOME={box.home}/theirs\n")
    box("install", "--name", "moved")
    assert (box.home / "theirs/systemd/user/devbox-phone-claude.service").exists()


def test_a_download_that_does_not_match_its_checksum_is_not_installed(box: Box) -> None:
    (box.state / "runs" / "shpool.socket").unlink()
    fake = 'while [ $# -gt 1 ]; do [ "$1" = -o ] && echo tampered > "$2"; shift; done'
    result = box("install", "--assistant", "claude", shpool="", curl=fake)
    assert result.returncode == 1 and "does not match its checksum" in result.stderr
    assert not (box.home / ".local/bin/shpool").exists()


def test_the_agents_guide_carries_the_steps_the_script_has() -> None:
    table = subprocess.run([str(SETUP), "steps"], capture_output=True, text=True, check=True, env={**os.environ, "HOME": "/nonexistent"}).stdout
    assert table in (SETUP.parent / "FOR_AGENTS.md").read_text()
